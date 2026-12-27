#ifndef RB_PRACTICE_DSP_H
#define RB_PRACTICE_DSP_H
#include <stdint.h>
#include <stdbool.h>

enum { RB_PAGE = 32768 };
typedef struct RBMixer RBMixer;
typedef struct {
    int generation, seekID;
    double sampleRate, duration, seek, rate, loopIn, loopOut, pitch, bpm, tempoRate, origin;
    float trim, low, lowMid, highMid, high, compressor, filter, volume, echo;
    bool playing, monitor, click;
} RBChannel;

typedef struct {
    double position;
    float peak;
    int seekID;
    bool ended;
} RBReadout;

RBMixer *rb_create(void);
void rb_destroy(RBMixer *m);
void rb_controls(RBMixer *m, RBChannel a, RBChannel b, float cross, float curve, int route, float monitor);
RBReadout rb_read(RBMixer *m, int channel);
int rb_gaps(RBMixer *m);
int rb_limited(RBMixer *m);
float rb_peak(RBMixer *m);
bool rb_cached(RBMixer *m, int channel, int generation, int page);
void rb_fill(RBMixer *m, int channel, int generation, int page, const float *left, const float *right, int count);
void rb_render(RBMixer *m, double sampleRate, int frames, float *left, float *right, float *cueL, float *cueR);
void rb_record(RBMixer *m, bool enabled);
int rb_drain(RBMixer *m, float *left, float *right, int capacity);
bool rb_overrun(RBMixer *m);

#ifdef __OBJC__
#import <CoreMIDI/CoreMIDI.h>
// Skip multiword non-channel events without interpreting their payload as MIDI 1 notes.
static inline void rb_midi(const MIDIEventList *list, void (^send)(uint32_t)) {
    const MIDIEventPacket *packet = list->packet;
    static const int sizes[16]={1,1,1,2,2,4,1,1,2,2,2,3,3,4,4,4};
    for(unsigned i=0;i<list->numPackets;i++,packet=MIDIEventPacketNext(packet)) {
        for(unsigned k=0;k<packet->wordCount;) {
            uint32_t word=packet->words[k];
            if((word>>28)==2) send(word);
            k+=sizes[word>>28];
        }
    }
}
#endif

#endif
