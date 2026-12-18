#include "../BarPower/Segments.h"
#include <stdint.h>
#include <stdlib.h>
#include <stdio.h>
#include <assert.h>

static uint8_t img[320][640][4];
static void rect(int x,int y,int w,int h) {
    for(int j=y-h; j<=y+h; j++)
        for(int i=x-w; i<=x+w; i++) {
            img[j][i][1]=240; img[j][i][2]=240;
        }
}
static void check(int number){
    for(int y=0;y<320;y++) for(int x=0;x<640;x++) {
        img[y][x][0]=237; img[y][x][1]=25; img[y][x][2]=36; img[y][x][3]=255;
    }
    const int table[10]={63,6,91,79,102,109,125,7,127,111};
    int v=number;
    for(int i=5;i>=0;--i) {
        int x=188+i*52, m=table[v%10];v/=10;
        if(m&1) rect(x+4,110,11,3);
        if(m&2) rect(x+17,124,3,9);
        if(m&4) rect(x+15,152,3,9);
        if(m&8) rect(x,166,11,3);
        if(m&16) rect(x-13,152,3,9);
        if(m&32) rect(x-11,124,3,9);
        if(m&64) rect(x+2,138,11,3);
    }
    rect(370,166,4,4);
    int got=BPReadDisplay(&img[0][0][0],640,320);
    printf("expected %d, got %d\n",number,got);
    assert(got==number);
}
int main(void) {
    assert(BPReadDisplay(&img[0][0][0],640,320)==-1);
    check(123456);check(789012);check(105089);check(100);check(0);
    return 0;
}
