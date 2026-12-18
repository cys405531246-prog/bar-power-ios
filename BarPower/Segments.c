#include "Segments.h"
#include <stdlib.h>
#include <math.h>
#include <string.h>

typedef struct { int x, y, w, h; float quality; } Dot;
typedef struct { const uint8_t *pix; int w, h; } Screen;
typedef struct { int value; float score; } Guess;

static inline int sample(Screen s, float x, float y) {
    int u = (int)(x+0.5f), v = (int)(y+0.5f);
    if (u < 0 || u >= s.w || v < 0 || v >= s.h) return 0;
    const uint8_t *p = s.pix + 4 * (v*s.w + u);
    return p[0] > 155 ? (p[1]+p[2])/2 : 0;
}
static inline float level(int m) {
    return fminf(1, fmaxf(0, (m-85) / 110.0f));
}
static inline int red(Screen s, int x, int y) {
    if (x<0 || y<0 || x>=s.w || y>=s.h) return 0;
    const uint8_t *p = s.pix + 4*(y*s.w+x);
    return p[0] > 145 && p[0] > p[1]+75 && p[0] > p[2]+50;
}
// A bright dot has a compact connected core surrounded by red light.
// Bounded work even on unrelated or very noisy photos.
static int dots(Screen s, Dot *out, int count, int slots, int threshold) {
    int n = s.w*s.h;
    uint8_t *mask = calloc((size_t)n,1);
    int *queue = malloc((size_t)n*sizeof(int));
    if (!mask || !queue) { free(mask); free(queue); return count; }
    for (int y=1; y<s.h-1; ++y)
        for(int x=1; x<s.w-1; ++x)
            mask[y*s.w+x] = sample(s,x,y) >= threshold;
    const int d[8] = {-1,1,-s.w,s.w,-s.w-1,-s.w+1,s.w-1,s.w+1};
    for(int i=s.w; i<n-s.w; ++i) {
        if(!mask[i]) continue;
        int l=i%s.w,r=l,t=i/s.w,b=t;
        queue[0]=i; mask[i]=0; int end=1;
        for(int j=0; j<end; ++j) {
            int k=queue[j], x=k%s.w,y=k/s.w;
            if(x<l) l=x;
            if(x>r) r=x;
            if(y<t) t=y;
            if(y>b) b=y;
            for(int z=0;z<8;z++) {
                int a=k+d[z];
                if(mask[a]) {mask[a]=0;queue[end++]=a;}
            }
        }
        int w=r-l+1,h=b-t+1,x=(l+r)/2,y=(t+b)/2;
        if(w<3 || h<3 || w>s.w/15 || h>s.h/10 || w>2*h || h>2*w || end<w*h*0.50f) continue;
        if(x<8*w || s.w-x<4*w || y<3*h) continue;
        int halo=0;
        for(int j=-1;j<=1;j++) for(int k=-1;k<=1;k++)
            if(j||k) halo+=red(s,x+j*w,y+k*h);
        if(halo<5) continue;
        float q = halo + 1.f - fabsf((float)w/h-1) - fabsf((float)y/s.h-.5f);
        int slot = count;
        for(int v=0;v<count;v++)
            if(abs(x-out[v].x)<3 && abs(y-out[v].y)<3) {slot=v; break;}
        if(slot==slots) {
            slot=0;
            for(int v=1;v<slots;v++) if(out[v].quality<out[slot].quality) slot=v;
        }
        if(slot<count && out[slot].quality>=q) continue;
        out[slot]=(Dot){x,y,w,h,q};
        if(slot==count) count++;
    }
    free(queue);free(mask);
    return count;
}

static Guess fit(Screen s, Dot dot, float pitch, float height, float slope, float offset) {
    // Segment order: top, upper right, lower right, bottom, lower left, upper left, middle.
    const uint8_t pattern[10]={63,6,91,79,102,109,125,7,127,111};
    const float dx[7]={0,.278f,.278f,0,-.278f,-.278f,0};
    const float dy[7]={-1,-.75f,-.25f,0,-.25f,-.75f,-.5f};
    int result=0;
    float total=0;
    for(int n=0;n<6;n++) {
        float x0=dot.x+(n-3.5f+offset)*pitch, y0=dot.y+(n-3.5f)*pitch*slope;
        float levels[7]; float strength=0;
        for(int j=0;j<7;j++) {
            int horiz=j==0 || j==3 || j==6;
            float x=x0 + (dx[j]-dy[j]*.088f)*pitch, y=y0+dy[j]*height;
            float ex=horiz ? pitch*.135f:0, ey=horiz ? 0:height*.102f;
            float v=(level(sample(s,x,y))*2 + level(sample(s,x-ex,y-ey))+level(sample(s,x+ex,y+ey)))*.25f;
            // Also sample both flanks. A slight shift should not erase a segment
            // and turn an 8 into a 9 on a sharp, square-edged display.
            float rx=horiz?0:pitch*.05f, ry=horiz?pitch*.05f:0;
            v=.58f*v+.21f*(level(sample(s,x-rx,y-ry))+level(sample(s,x+rx,y+ry)));
            levels[j]=v;
            strength+=v;
        }
        if(strength<1.13f) return (Guess){-1,0};
        float minErr=100,second=100; int digit=0;
        for(int d=0;d<10;d++) {
            float err=0;
            for(int j=0;j<7;j++) {
                float diff=levels[j]-((pattern[d]>>j)&1);
                err+=diff*diff;
            }
            if(err<minErr) {second=minErr;minErr=err;digit=d;}
            else if(err<second) second=err;
        }
        if(minErr>1.22f || second-minErr<.09f) return (Guess){-1,0};
        float blank=level(sample(s,x0,y0-.25f*height))+level(sample(s,x0+.07f*pitch,y0-.75f*height));
        total+=minErr+.26f*blank;
        result=result*10+digit;
    }
    return (Guess){result,1-total/42.f};
}

int32_t BPReadDisplay(const uint8_t *rgba, int32_t width, int32_t height) {
    if(!rgba || width<90 || height<30 || width>2400 || height>2400) return -1;
    Screen s={rgba,width,height}; Dot a[12];
    int count=dots(s,a,0,12,145);
    count=dots(s,a,count,12,193);
    Guess best={-1,0}, alt={-1,0};
    for(int k=0;k<count;k++) {
        Dot dot=a[k];
        float size=(dot.w+dot.h)*.5f;
        float maxP=fminf(size*11.f,fminf(dot.x/3.78f,(width-dot.x)/1.82f));
        for(float p=fmaxf(13,size*2.95f);p<=maxP;p*=1.014f) {
            for(int j=-4;j<=4;j++) for(int t=-3;t<=3;t++) for(int z=-1;z<=1;z++) {
                float slope=j*.022f;
                float h=p*(1.067f+.032f*t);
                Guess g=fit(s,dot,p,h,slope,z*.042f);
                if(g.value<0) continue;
                g.score-=fabsf(slope)*.07f+abs(t)*.001f+abs(z)*.001f;
                if(g.score>best.score) {
                    if(g.value!=best.value) alt=best;
                    best=g;
                } else if(g.value!=best.value && g.score>alt.score) alt=g;
            }
        }
    }
    if(best.score<.936f || best.score-alt.score<.006f) return -1;
    return best.value;
}
