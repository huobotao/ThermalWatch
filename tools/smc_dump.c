// smc_dump.c — read Apple SMC fan RPM + all temperature sensors without root.
// Build: clang -O2 smc_dump.c -framework IOKit -framework CoreFoundation -o smc_dump
#include <stdio.h>
#include <string.h>
#include <stdint.h>
#include <IOKit/IOKitLib.h>

typedef struct { char major, minor, build, reserved[1]; uint16_t release; } SMCVers;
typedef struct { uint16_t version, length; uint32_t cpuPLimit, gpuPLimit, memPLimit; } SMCPLimit;
typedef struct { uint32_t dataSize; uint32_t dataType; char dataAttributes; } SMCKeyInfo;
typedef char SMCBytes[32];
typedef struct {
    uint32_t key;
    SMCVers vers;
    SMCPLimit pLimit;
    SMCKeyInfo keyInfo;
    char result, status, data8;
    uint32_t data32;
    SMCBytes bytes;
} SMCParam;

enum { KERNEL_INDEX_SMC = 2, CMD_READ_BYTES = 5, CMD_READ_KEYINFO = 9, CMD_READ_INDEX = 8, CMD_READ_PLIMIT = 11 };

static io_connect_t conn = 0;

static uint32_t s2k(const char *s){ return ((uint32_t)s[0]<<24)|((uint32_t)s[1]<<16)|((uint32_t)s[2]<<8)|(uint32_t)s[3]; }
static void k2s(uint32_t k, char *o){ o[0]=k>>24;o[1]=k>>16;o[2]=k>>8;o[3]=k;o[4]=0; }
static void t2s(uint32_t t, char *o){ o[0]=t>>24;o[1]=t>>16;o[2]=t>>8;o[3]=t;o[4]=0; for(int i=0;i<4;i++) if(o[i]==0)o[i]=' '; }

static kern_return_t call(SMCParam *in, SMCParam *out){
    size_t os = sizeof(SMCParam);
    return IOConnectCallStructMethod(conn, KERNEL_INDEX_SMC, in, sizeof(SMCParam), out, &os);
}

static kern_return_t readKey(const char *key, SMCParam *val){
    SMCParam in, out;
    memset(&in,0,sizeof in); memset(&out,0,sizeof out);
    in.key = s2k(key); in.data8 = CMD_READ_KEYINFO;
    if(call(&in,&out)!=KERN_SUCCESS) return KERN_FAILURE;
    val->keyInfo.dataSize = out.keyInfo.dataSize;
    val->keyInfo.dataType = out.keyInfo.dataType;
    memset(&in,0,sizeof in); memset(&out,0,sizeof out);
    in.key = s2k(key); in.data8 = CMD_READ_BYTES;
    in.keyInfo.dataSize = val->keyInfo.dataSize;
    if(call(&in,&out)!=KERN_SUCCESS) return KERN_FAILURE;
    memcpy(val->bytes, out.bytes, sizeof out.bytes);
    return KERN_SUCCESS;
}

static float decode(SMCParam *v){
    uint32_t t = v->keyInfo.dataType; uint8_t *b=(uint8_t*)v->bytes; uint32_t sz=v->keyInfo.dataSize;
    char ts[5]; t2s(t,ts);
    if(strcmp(ts,"flt ")==0 && sz==4){ float f; memcpy(&f,b,4); return f; }
    if(strcmp(ts,"ioft")==0 && sz==8){ uint64_t u=0; for(int i=0;i<8;i++) u|=((uint64_t)b[i])<<(8*i); return (float)u/65536.0f; }
    if(strcmp(ts,"sp78")==0 && sz==2){ int16_t i=(b[0]<<8)|b[1]; return i/256.0f; }
    if(strcmp(ts,"ui8 ")==0 || (ts[0]=='u'&&ts[1]=='i'&&ts[2]=='8')){ return (float)b[0]; }
    if(strcmp(ts,"ui16")==0){ return (float)((b[0]<<8)|b[1]); }
    if(strcmp(ts,"ui32")==0){ return (float)(((uint32_t)b[0]<<24)|(b[1]<<16)|(b[2]<<8)|b[3]); }
    if(strcmp(ts,"fpe2")==0 && sz==2){ return (float)(((b[0]<<8)|b[1])>>2); }
    return -99999.0f;
}

int main(void){
    io_service_t svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"));
    if(!svc){ printf("ERR: AppleSMC not found\n"); return 1; }
    if(IOServiceOpen(svc, mach_task_self(), 0, &conn)!=KERN_SUCCESS){ printf("ERR: open failed\n"); return 1; }
    IOObjectRelease(svc);

    // fan count
    SMCParam v; int nfan=0;
    if(readKey("FNum",&v)==KERN_SUCCESS) nfan=(int)decode(&v);
    printf("FANS=%d\n", nfan);
    for(int i=0;i<nfan;i++){
        char k[5]; snprintf(k,5,"F%dAc",i);
        if(readKey(k,&v)==KERN_SUCCESS) printf("FAN%d_RPM=%.0f\n", i, decode(&v));
        snprintf(k,5,"F%dMn",i); if(readKey(k,&v)==KERN_SUCCESS) printf("FAN%d_MIN=%.0f\n", i, decode(&v));
        snprintf(k,5,"F%dMx",i); if(readKey(k,&v)==KERN_SUCCESS) printf("FAN%d_MAX=%.0f\n", i, decode(&v));
    }

    SMCParam pin, pout; memset(&pin,0,sizeof pin); memset(&pout,0,sizeof pout);
    pin.data8 = CMD_READ_PLIMIT;
    if(call(&pin,&pout)==KERN_SUCCESS){
        printf("PLIMIT_CPU=%u\n", pout.pLimit.cpuPLimit);
        printf("PLIMIT_GPU=%u\n", pout.pLimit.gpuPLimit);
        printf("PLIMIT_MEM=%u\n", pout.pLimit.memPLimit);
    }

    // enumerate all keys, dump T* (temps) and P* (power) floats
    SMCParam in,out; memset(&in,0,sizeof in); memset(&out,0,sizeof out);
    in.key=s2k("#KEY"); in.data8=CMD_READ_KEYINFO; call(&in,&out);
    in.data8=CMD_READ_BYTES; in.keyInfo.dataSize=out.keyInfo.dataSize; call(&in,&out);
    uint32_t total=((uint8_t)out.bytes[0]<<24)|((uint8_t)out.bytes[1]<<16)|((uint8_t)out.bytes[2]<<8)|(uint8_t)out.bytes[3];
    printf("TOTAL_KEYS=%u\n", total);

    for(uint32_t idx=0; idx<total; idx++){
        memset(&in,0,sizeof in); memset(&out,0,sizeof out);
        in.data8=CMD_READ_INDEX; in.data32=idx;
        if(call(&in,&out)!=KERN_SUCCESS) continue;
        uint32_t key=out.key; char ks[5]; k2s(key,ks);
        if(ks[0]!='T' && ks[0]!='P') continue;
        if(readKey(ks,&v)!=KERN_SUCCESS) continue;
        float val=decode(&v);
        if(val<=-99998.0f) continue;
        char ts[5]; t2s(v.keyInfo.dataType, ts);
        // temps: plausible range; power keys: report all
        if(ks[0]=='T'){ if(val>-20 && val<150) printf("T %s=%.1f\n", ks, val); }
        else { if(val>0.01 && val<2000) printf("P %s=%.2f\n", ks, val); }
    }
    IOServiceClose(conn);
    return 0;
}
