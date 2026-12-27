// Two decks advance in one render callback. Decoders may wait for a page,
// but the render thread only tries locks and never touches the filesystem.
#include "PracticeDSP.h"
#include <stdlib.h>
#include <math.h>
#include <string.h>
#include <stdatomic.h>
#include <os/lock.h>

enum { PAGES = 24, ECHO = 192000, RING = 262144 };
typedef struct { float l,r; } Pair;
static inline Pair add(Pair a, Pair b) { return (Pair){a.l+b.l, a.r+b.r}; }
static inline Pair mul(Pair a, float g) { return (Pair){a.l*g,a.r*g}; }
static inline Pair blend(Pair a, Pair b, float x) { return add(a,mul(add(b,mul(a,-1)),x)); }
static inline float peak(Pair a) { return fmaxf(fabsf(a.l),fabsf(a.r)); }

typedef struct {
    os_unfair_lock lock;
    int generation, number;
    Pair samples[RB_PAGE+1];
} Page;
typedef struct {
    Page pages[PAGES];
    int writeIndex,missingPage;
    Page *pin[3];
    int seekID,generation,delayIndex,delayCount,grain;
    double position,head,tail;
    float envelope;
    Pair bass,middle,treble,filtered,delay[ECHO],last;
    float gain,fade,meter;
    bool ended,missing;
    RBChannel smooth;
} Deck;
typedef struct { RBChannel decks[2]; float cross, curve, monitor; int route; } Controls;
struct RBMixer {
    os_unfair_lock lock;
    Controls requested,active;
    RBReadout status[2];
    Deck decks[2];
    float master,limiter;
    atomic_int gaps,limited;
    atomic_bool record,overrun;
    atomic_uint write,read;
    Pair ring[RING];
};
RBMixer *rb_create(void) {
    RBMixer *m=calloc(1,sizeof(RBMixer));
    if (m) m->limiter=1;
    return m;
}
void rb_destroy(RBMixer *m) { free(m); }
void rb_controls(RBMixer *m,RBChannel a,RBChannel b,float cross,float curve,int route,float monitor) {
    os_unfair_lock_lock(&m->lock);
    m->requested=(Controls){{a,b},cross,curve,monitor,route};
    os_unfair_lock_unlock(&m->lock);
}
RBReadout rb_read(RBMixer *m,int i) {
    os_unfair_lock_lock(&m->lock);
    RBReadout value=m->status[i];
    os_unfair_lock_unlock(&m->lock);
    return value;
}
float rb_peak(RBMixer *m) {
    os_unfair_lock_lock(&m->lock);
    float value=m->master;
    os_unfair_lock_unlock(&m->lock);
    return value;
}
int rb_limited(RBMixer *m) { return atomic_load(&m->limited); }
int rb_gaps(RBMixer *m) { return atomic_load(&m->gaps); }
// Exactly one serial decoder queue per deck owns page metadata and eviction.
bool rb_cached(RBMixer *m,int i,int gen,int page) {
    Deck *d=&m->decks[i];
    for(int j=0;j<PAGES;j++)
        if(d->pages[j].number==page && d->pages[j].generation==gen) return true;
    return false;
}
void rb_fill(RBMixer *m,int i,int gen,int page,const float *l,const float *r,int n) {
    if(n<0 || n>RB_PAGE) return;
    Deck *d=&m->decks[i];
    Page *p=&d->pages[d->writeIndex++ % PAGES];
    os_unfair_lock_lock(&p->lock);
    p->number=page; p->generation=gen;
    for(int j=0;j<n;j++) p->samples[j]=(Pair){isfinite(l[j])?l[j]:0,isfinite(r[j])?r[j]:0};
    for(int j=n;j<=RB_PAGE;j++) p->samples[j]=n?p->samples[n-1]:(Pair){0};
    os_unfair_lock_unlock(&p->lock);
}
static void releasePages(Deck *d) {
    for(int j=0;j<3;j++) if(d->pin[j]) {
        os_unfair_lock_unlock(&d->pin[j]->lock); d->pin[j]=NULL;
    }
}
static Pair sample(Deck *d,double frame) {
    if(frame<0) return (Pair){0};
    int64_t index=(int64_t)frame;
    int page=(int)(index/RB_PAGE), offset=(int)(index%RB_PAGE);
    // A cold seek must not rescan and lock every cache slot for every sample.
    if(page==d->missingPage) return (Pair){0};
    Page *p=NULL;
    for(int j=0;j<3;j++) if(d->pin[j] && d->pin[j]->number==page) { p=d->pin[j];break; }
    if(!p) {
        if(d->pin[2]) releasePages(d);
        for(int j=0;j<PAGES;j++) {
            Page *q=&d->pages[j];
            if(q==d->pin[0] || q==d->pin[1] || !os_unfair_lock_trylock(&q->lock)) continue;
            if(q->generation==d->generation && q->number==page) {
                p=q; d->pin[d->pin[0]?(d->pin[1]?2:1):0]=q; break;
            }
            os_unfair_lock_unlock(&q->lock);
        }
        if(!p) { d->missingPage=page;d->missing=true; return (Pair){0}; }
    }
    return blend(p->samples[offset],p->samples[offset+1],(float)(frame-index));
}
// Two overlapping pitch heads follow the same transport. Choose the new
// head by local waveform similarity to reduce combing on sustained notes.
static Pair stretch(Deck *d,double frame,double step,int hop) {
    if(d->grain==0) {
        d->tail=d->head;
        double best=frame;
        if(d->tail>0 && frame>512) {
            float cost=INFINITY;
            for(int k=-384;k<=384;k+=8) {
                float sum=0;
                for(int j=0;j<64;j+=4) {
                    float diff=sample(d,d->tail+j*step).l-sample(d,frame+k+j*step).l;
                    sum+=diff*diff;
                }
                if(sum<cost) { best=frame+k;cost=sum; }
            }
        } else d->tail=frame;
        d->head=best;
    }
    float x=(float)d->grain/hop; x=x*x*(3-2*x);
    Pair out=blend(sample(d,d->tail),sample(d,d->head),x);
    d->head+=step;d->tail+=step;d->grain=(d->grain+1)%hop;
    return out;
}
typedef struct { float low,middle,high,filter,level,attack,release; int hop,echo; } Coeff;
// The delay runs on the output clock. Only the dry input follows transport.
static Pair applyEcho(Deck *d,const RBChannel *c,Coeff f,Pair x) {
    Pair tail=d->delayCount>=f.echo ? d->delay[(d->delayIndex+ECHO-f.echo)%ECHO] : (Pair){0};
    if(d->delayCount<ECHO) d->delayCount++;
    d->delay[d->delayIndex]=add(x,mul(tail,0.42f));
    d->delayIndex=(d->delayIndex+1)%ECHO;
    d->smooth.echo+=(c->echo-d->smooth.echo)*0.004f;
    x=add(d->last,mul(tail,d->smooth.echo));
    d->meter=fmaxf(d->meter,peak(x));
    d->gain+=(f.level-d->gain)*0.004f;
    return x;
}
static Pair tick(Deck *d,const RBChannel *c,Coeff f,double sr) {
    if(!c->playing || d->ended || c->sampleRate<=0 || c->rate==0) {
        d->last=mul(d->last,0.97f);
        return applyEcho(d,c,f,(Pair){0});
    }
    double t=d->position;
    if(c->loopOut>c->loopIn && c->loopOut-c->loopIn>=0.01) {
        if(c->rate>0 && t>=c->loopOut) t=c->loopIn+fmod(t-c->loopOut,c->loopOut-c->loopIn);
        if(c->rate<0 && t<c->loopIn) t=c->loopOut-fmod(c->loopIn-t,c->loopOut-c->loopIn);
        if(t!=d->position) { d->grain=0; d->head=0; d->fade=0; }
    }
    if(t>=c->duration || (t<0 && c->rate<0)) { d->ended=true;d->last=(Pair){0};return applyEcho(d,c,f,(Pair){0}); }
    d->position=t+c->rate/sr;
    if(t<0) return (Pair){0}; // linked deck waiting for its start
    Pair x;
    if(c->pitch>0 && c->rate>0 && fabs(c->pitch-c->rate)>0.0001)
        x=stretch(d,t*c->sampleRate,c->pitch*c->sampleRate/sr,f.hop);
    else { x=sample(d,t*c->sampleRate); d->grain=0;d->head=0; }
    d->fade=fminf(1,d->fade+0.005f);
    RBChannel *s=&d->smooth;
    #define SMOOTH(field) s->field += (c->field-s->field)*0.004f
    SMOOTH(low); SMOOTH(lowMid); SMOOTH(highMid); SMOOTH(compressor); SMOOTH(high); SMOOTH(trim);
    // Linked stereo peak follower with soft makeup. At zero the gain is unity.
    x=mul(x,s->trim);
    float level=peak(x);
    d->envelope+=(level-d->envelope)*(level>d->envelope?f.attack:f.release);
    x=mul(x,(1+2*s->compressor)/(1+2.5f*s->compressor*d->envelope));
    // Complementary bands sum to the original signal at the center detents.
    d->bass=blend(d->bass,x,f.low);
    d->middle=blend(d->middle,x,f.middle);
    d->treble=blend(d->treble,x,f.high);
    x=add(add(mul(d->bass,s->low-s->lowMid),mul(d->middle,s->lowMid-s->highMid)),
          add(mul(d->treble,s->highMid-s->high),mul(x,s->high)));
    d->filtered=blend(d->filtered,x,f.filter);
    if(c->filter< -0.01) x=d->filtered;
    if(c->filter>0.01) x=add(x,mul(d->filtered,-1));
    if(c->click && c->bpm>0) {
        double beat=(t-c->origin)*c->bpm/60;
        double phase=(beat-floor(beat))*60/c->bpm;
        if(phase<0.015) {
            float hz=fmod(floor(beat),4)==0?1500:1000;
            float click=0.19f*(1-phase/0.015)*sinf(6.2831853f*hz*phase);
            x=add(x,(Pair){click,click});
        }
    }
    d->last=mul(x,d->fade);
    return applyEcho(d,c,f,d->last);
}
static inline float clip(float value) { return fmaxf(-1,fminf(1,value)); }
void rb_render(RBMixer *m,double sr,int frames,float *l,float *r,float *cl,float *cr) {
    if(os_unfair_lock_trylock(&m->lock)) {
        m->active=m->requested;
        os_unfair_lock_unlock(&m->lock);
    }
    Controls *ctl=&m->active;
    Coeff f[2];
    for(int i=0;i<2;i++) {
        Deck *d=&m->decks[i]; RBChannel *c=&ctl->decks[i];
        if(c->generation!=d->generation) {
            d->generation=c->generation; d->smooth=*c; d->envelope=0; d->bass=d->middle=d->filtered=d->treble=d->last=(Pair){0};
            d->delayIndex=0; d->delayCount=0;
        }
        if(c->seekID!=d->seekID) {
            d->seekID=c->seekID; d->position=c->seek;d->ended=false;d->grain=0;d->head=0;d->fade=0;
        }
        d->meter=0;d->missing=false;d->missingPage=-1;
        float cross=i?ctl->cross:1-ctl->cross;
        float level=ctl->curve<0 ? cross : powf(sinf(cross*1.57079633f),1-ctl->curve*0.94f);
        float hz=c->filter<0 ? 20000*powf(0.003f,-c->filter) : 30*powf(450,c->filter);
        f[i]=(Coeff){1-expf(-6.2831853f*200/sr),1-expf(-6.2831853f*800/sr),1-expf(-6.2831853f*3200/sr),
            1-expf(-6.2831853f*hz/sr),level*c->volume,1-expf(-1/(0.004f*sr)),1-expf(-1/(0.14f*sr)),(int)(sr*0.023),
            (int)fmin(ECHO-1,sr*30/fmax(30,c->bpm*c->tempoRate))};
    }
    float meter=0;
    bool limited=false;
    const float release=1-expf(-1/(0.09f*sr));
    bool rec=atomic_load(&m->record);
    unsigned w=atomic_load(&m->write), start=atomic_load(&m->read);
    for(int j=0;j<frames;j++) {
        Pair out={0},cue={0};
        for(int i=0;i<2;i++) {
            Deck *d=&m->decks[i]; RBChannel *c=&ctl->decks[i];
            Pair x=tick(d,c,f[i],sr);
            out=add(out,mul(x,d->gain));
            if(c->monitor) cue=add(cue,x);
        }
        // Leave headroom for two correlated decks at equal-power center.
        out=mul(out,0.65f);
        float g=0.96f/fmaxf(0.96f,peak(out));
        limited |= g<1;
        m->limiter=fminf(g,m->limiter+(1-m->limiter)*release);
        out=mul(out,m->limiter); meter=fmaxf(meter,peak(out));
        cue=mul(cue,ctl->monitor);
        if(rec) {
            if(w-start<RING) m->ring[(w++)%RING]=out;
            else atomic_store(&m->overrun,true);
        }
        l[j]=ctl->route==1?(out.l+out.r)*0.5f:out.l;
        r[j]=ctl->route==1?clip((cue.l+cue.r)*0.5f):out.r;
        if(cl && cr) { cl[j]=clip(cue.l);cr[j]=clip(cue.r); }
    }
    if(limited) atomic_fetch_add(&m->limited,1);
    atomic_store(&m->write,w);
    for(int i=0;i<2;i++) {
        Deck *d=&m->decks[i]; releasePages(d);
        if(d->missing) atomic_fetch_add(&m->gaps,1);
    }
    if(os_unfair_lock_trylock(&m->lock)) {
        for(int i=0;i<2;i++) {
            Deck *d=&m->decks[i];
            m->status[i]=(RBReadout){d->position,fmaxf(d->meter,m->status[i].peak*0.98f),d->seekID,d->ended};
        }
        m->master=fmaxf(meter,m->master*0.98f);
        os_unfair_lock_unlock(&m->lock);
    }
}
void rb_record(RBMixer *m,bool enabled) {
    if(enabled) { atomic_store(&m->overrun,false);atomic_store(&m->read,atomic_load(&m->write)); }
    atomic_store(&m->record,enabled);
}
bool rb_overrun(RBMixer *m) { return atomic_load(&m->overrun); }
int rb_drain(RBMixer *m,float *l,float *r,int capacity) {
    unsigned start=atomic_load(&m->read),n=atomic_load(&m->write)-start;
    if(n>(unsigned)capacity) n=capacity;
    for(unsigned i=0;i<n;i++) { Pair v=m->ring[(start+i)%RING]; l[i]=v.l;r[i]=v.r; }
    atomic_store(&m->read,start+n);
    return (int)n;
}
