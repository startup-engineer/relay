// Opt-in macOS integration check. Never starts a host, device output or MIDI notes.
#define main hostEntry
#include "../Sources/Relay/main.mm"
#undef main

static bool waitForCount(unsigned expected){
 NSDate *deadline=[NSDate dateWithTimeIntervalSinceNow:3];
 while(midiSourceCount.load()!=expected&&deadline.timeIntervalSinceNow>0)
  [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.02]];
 return midiSourceCount.load()==expected;
}

int main(int argc,char **argv){@autoreleasepool{
 if(argc==2){
  MIDIClientRef client=0;MIDIEndpointRef source=0;
  if(MIDIClientCreate(CFSTR("Relay test"),nullptr,nullptr,&client)||
     MIDISourceCreateWithProtocol(client,CFSTR("Relay test input"),kMIDIProtocol_1_0,&source))return 1;
  getchar();
  MIDIEndpointDispose(source);
  MIDIClientDispose(client);
  return 0;
 }
 connectMIDI();
 dispatch_sync(midiQueue,^{});
 unsigned initial=midiSourceCount.load();
 bool ok=midi&&inputPort&&initial<64;
 for(int i=0;ok&&i<2;i++){
  NSTask *sender=[NSTask new];
  sender.launchPath=@(argv[0]);sender.arguments=@[@"--source"];
  NSPipe *pipe=[NSPipe pipe];sender.standardInput=pipe;
  [sender launch];
  bool added=waitForCount(initial+1);
  [pipe.fileHandleForWriting closeFile];
  [sender waitUntilExit];
  ok=added&&sender.terminationStatus==0&&waitForCount(initial);
 }
 disconnectMIDI();
 if(!ok){fprintf(stderr,"CoreMIDI attach/detach count mismatch\n");return 1;}
 puts("PASS: two live CoreMIDI source attach and detach cycles");
 return 0;
}}
