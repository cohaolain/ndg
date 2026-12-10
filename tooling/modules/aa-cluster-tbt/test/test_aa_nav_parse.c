/* host test driver for aa_nav_parse.h: stdin lines "<type-hex> <body-hex>" -> after each line "rc=<n> <json>" */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "../aa_nav_parse.h"
int main(int argc, char **argv){
  if (argc>1 && !strcmp(argv[1],"dump")){          /* discovery dump: "<type> <hex>" -> the decoded field tree */
    char line[70000]; static uint8_t body[33000];
    while (fgets(line,sizeof line,stdin)){ char *p=line; while (*p && *p!=' ') p++; size_t n=0;
      while (*p){ while (*p==' ') p++; unsigned b; if (sscanf(p,"%2x",&b)!=1) break; body[n++]=(uint8_t)b; p+=2; }
      char o[1800]; pb_dump(body,n,o,sizeof o); printf("%s\n",o); }
    return 0; }
  nav_state_t s; nav_init(&s); char line[70000]; static uint8_t body[33000]; unsigned long rec=0;
  while (fgets(line,sizeof line,stdin)){
    unsigned type; char *p=line; if (sscanf(p,"%x",&type)!=1) continue;
    while (*p && *p!=' ') p++;
    size_t n=0; while (*p){ while (*p==' ') p++; unsigned b; if (sscanf(p,"%2x",&b)!=1) break; body[n++]=(uint8_t)b; p+=2; }
    int rc=nav_feed(&s,type,body,n); char j[4096]; nav_json(&s,j,sizeof j,++rec,0,0,0,1,1);
    printf("rc=%d %s",rc,j); fflush(stdout); }
  return 0; }
