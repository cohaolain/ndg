/* shmpeek (no libc): shmpeek ID [OFF OR AND]  (decimal id, hex off/or/and). VM research, RAM only. */
typedef unsigned long u64;
static long sc(long n,long a,long b,long c){long r;__asm__ volatile("syscall":"=a"(r):"a"(n),"D"(a),"S"(b),"d"(c):"rcx","r11","memory");return r;}
static void out(const char*s,long n){sc(1,1,(long)s,n);}
static u64 num(const char*s,int base){u64 v=0;for(;*s;s++){int d=(*s>='0'&&*s<='9')?*s-'0':(*s>='a'&&*s<='f')?*s-'a'+10:(*s>='A'&&*s<='F')?*s-'A'+10:99;if(d>=base)break;v=v*base+d;}return v;}
static const char H[]="0123456789abcdef";
static void hx(unsigned char b,char sep){char t[3]={H[b>>4],H[b&15],sep};out(t,3);}
struct ipc_perm_{int key;unsigned uid,gid,cuid,cgid;unsigned short mode,p1,seq,p2;u64 r1,r2;};
struct shmid_ds_{struct ipc_perm_ p;u64 segsz;long at,dt,ct;int cpid,lpid;u64 nattch,r4,r5;};
void __attribute__((noreturn)) mainc(long *sp){
  int argc=(int)sp[0]; char**argv=(char**)(sp+1); struct shmid_ds_ ds; long id,i;
  if(argc<2) sc(60,2,0,0);
  id=num(argv[1],10);
  if(sc(31,id,2/*IPC_STAT*/,(long)&ds)<0){out("stat fail\n",10);sc(60,1,0,0);}
  unsigned char*p=(unsigned char*)sc(30,id,0,argc>4?0:010000/*SHM_RDONLY*/);
  if((long)p<0 && (long)p>-4096){out("shmat fail\n",11);sc(60,1,0,0);}
  if(argc>4){u64 off=num(argv[2],16),o=num(argv[3],16),a=num(argv[4],16); if(off<ds.segsz){unsigned char b=p[off];p[off]=(unsigned char)((b&a)|o);out("before ",7);hx(b,' ');out("after ",6);hx(p[off],'\n');}}
  for(i=0;i<(long)ds.segsz&&i<256;i++) hx(p[i],(i%16==15)?'\n':' ');
  out("\n",1); sc(60,0,0,0); for(;;);}
__asm__(".globl _start\n_start:\n mov %rsp,%rdi\n and $-16,%rsp\n call mainc\n");
