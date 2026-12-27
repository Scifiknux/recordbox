#include "../RecordboxMobile/Sources/PracticeDSP.h"
#include <stdlib.h>
#include <assert.h>
#include <math.h>
#include <stdio.h>

static float left[RB_PAGE],right[RB_PAGE],cueL[RB_PAGE],cueR[RB_PAGE],testWave[RB_PAGE];
static RBChannel channel(void) {
    return (RBChannel){.generation=1,.seekID=1,.playing=true,.rate=1,.sampleRate=48000,
        .duration=1,.volume=1,.trim=1,.low=1,.lowMid=1,.highMid=1,.high=1,.bpm=120,.tempoRate=1};
}
static void render(RBMixer *m,int frames) {
    rb_render(m,48000,frames,left,right,cueL,cueR);
    for(int i=0;i<frames;i++) {
        assert(isfinite(left[i]) && isfinite(right[i]));
        assert(fabsf(left[i])<=0.961 && fabsf(right[i])<=0.961);
    }
}
static double energy(RBChannel a, int frequency) {
    RBMixer *m=rb_create(); assert(m);
    for(int i=0;i<RB_PAGE;i++) testWave[i]=0.05*sin(2*M_PI*frequency*i/48000);
    rb_fill(m,0,1,0,testWave,testWave,RB_PAGE);
    rb_controls(m,a,channel(),0,0,0,1);
    render(m,24000);
    double sum=0;
    for(int i=12000;i<24000;i++) sum+=left[i]*left[i];
    rb_destroy(m);
    return sum/12000;
}
static void pausedEcho(void) {
    RBMixer *m=rb_create(); assert(m);
    RBChannel a=channel(),b=channel();
    b.playing=false;
    for(int i=0;i<RB_PAGE;i++) testWave[i]=0.25;
    rb_fill(m,0,1,0,testWave,testWave,RB_PAGE);
    rb_controls(m,a,b,0,0,0,1);
    render(m,4800);
    double position=rb_read(m,0).position;
    a.playing=false;
    a.echo=1;
    rb_controls(m,a,b,0,0,0,1);
    render(m,24000);
    // Half-beat repeats at 120 BPM, starting 12000 frames after input.
    assert(fabs(left[6000])<0.001);
    assert(fabs(left[8000]-0.65*0.25)<0.001);
    assert(fabs(right[20000]-0.65*0.25*0.42)<0.001);
    assert(rb_read(m,0).position==position);
    a.generation++;
    rb_controls(m,a,b,0,0,0,1);
    render(m,12000);
    assert(left[8000]==0);
    rb_destroy(m);
}
static void fullScaleBlend(void) {
    RBMixer *m=rb_create();assert(m);
    RBChannel a=channel();
    a.duration=2;
    for(int i=0;i<RB_PAGE;i++) testWave[i]=1;
    for(int deck=0;deck<2;deck++) for(int page=0;page<2;page++)
        rb_fill(m,deck,1,page,testWave,testWave,RB_PAGE);
    rb_controls(m,a,a,0.5,0,0,1);
    for(int n=0;n<120;n++) {
        render(m,512);
        if(n>4) for(int j=0;j<512;j++) assert(left[j]>0.91 && left[j]<0.93);
    }
    assert(rb_limited(m)==0 && rb_gaps(m)==0);
    rb_destroy(m);
}
int main(void) {
    fullScaleBlend();
    pausedEcho();
    RBChannel probe=channel();
    assert(fabs(energy(probe,400)-0.65*0.65*0.00125)<0.00001);
    probe.compressor=1;
    assert(energy(probe,400)>0.0025);
    probe.compressor=0;
    probe.low=probe.lowMid=probe.highMid=probe.high=0;
    assert(energy(probe,400)<1e-9);
    probe.lowMid=1;
    assert(energy(probe,400)>energy(probe,1600));
    probe.lowMid=0; probe.highMid=1;
    assert(energy(probe,1600)>energy(probe,400));
    RBMixer *m=rb_create();assert(m);
    RBChannel a=channel(),b=channel();
    for(int i=0;i<RB_PAGE;i++) testWave[i]=0.25;
    rb_fill(m,0,1,0,testWave,testWave,RB_PAGE);
    for(int i=0;i<RB_PAGE;i++) testWave[i]=-0.5;
    rb_fill(m,1,1,0,testWave,testWave,RB_PAGE);
    b.monitor=true;
    rb_controls(m,a,b,0,0,0,1);
    render(m,4800);
    assert(fabs(left[4799]-0.65*0.25)<0.001 && fabs(cueL[4799]+0.5)<0.001);
    assert(fabs(rb_read(m,0).position-0.1)<1e-9);
    assert(rb_read(m,0).position==rb_read(m,1).position);
    rb_controls(m,a,b,1,0,0,1);
    render(m,4800);
    assert(fabs(left[4799]+0.65*0.5)<0.001);
    a.seek=0.1; a.seekID++;a.loopIn=0.1;a.loopOut=0.15;
    b.seekID++;b.seek=-0.1;
    rb_controls(m,a,b,0,0,1,1);
    render(m,6000);
    assert(fabs(rb_read(m,0).position-0.125)<1e-9);
    assert(fabs(rb_read(m,1).position-0.025)<1e-9);
    assert(right[3000]==0 && fabs(right[5999]+0.5)<0.001);
    a.loopIn=a.loopOut=0;a.rate=-1;a.seekID++;a.seek=0.25;
    rb_controls(m,a,b,0,0,0,1);render(m,2400);
    assert(fabs(rb_read(m,0).position-0.2)<1e-9);
    a.rate=1;a.trim=8;rb_controls(m,a,b,0,0,0,1);
    rb_record(m,true);render(m,4096);rb_record(m,false);
    assert(rb_peak(m)>0.95 && rb_limited(m)>0);
    assert(rb_drain(m,cueL,cueR,8192)==4096);
    assert(cueL[4095]==left[4095] && cueR[4095]==right[4095]);
    assert(rb_drain(m,cueL,cueR,8192)==0);
    assert(rb_gaps(m)==0);
    // A new file generation cannot play stale audio even at the same offset.
    a.generation++;a.seekID++;a.seek=0;b.playing=false;
    rb_controls(m,a,b,0,0,0,1);render(m,4096);
    assert(fabs(left[4095])<0.0001 && rb_gaps(m)>0);
    for(int i=0;i<RB_PAGE;i++) testWave[i]=0.35*sinf(2*M_PI*440*i/48000);
    rb_fill(m,0,2,0,testWave,testWave,RB_PAGE);
    a.seekID++;a.rate=1.15;a.pitch=1;a.trim=1;
    rb_controls(m,a,b,0,0,0,1);render(m,24000);
    int crossings=0;
    for(int i=4800;i<24000;i++) if(left[i-1]<0 && left[i]>=0) crossings++;
    assert(abs(crossings-176)<6);
    assert(fabs(rb_read(m,0).position-0.575)<1e-8);
    rb_destroy(m);
    puts("PASS: full-scale overlap across PCM pages, paused echo, four-band EQ, compressor, shared clock, faders, pre-fader cue, split, linked start, loops, reverse, limiter, recording, generation isolation, pitch lock");
}
