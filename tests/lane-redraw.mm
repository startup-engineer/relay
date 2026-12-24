// Offline forced repaint benchmark. No device, plug-in, or live session.
#include <chrono>
#define main hostEntry
#include "../Sources/Relay/main.mm"
#undef main

int main(int argc,char **argv){@autoreleasepool{
 if(argc!=2){fprintf(stderr,"Pass a saved project containing sample tracks\n");return 1;}
 auto project=[RelayProject read:[NSDictionary dictionaryWithContentsOfFile:@(argv[1])]];
 engine.project=[RelayProject new];
 engine.setBpm(project.bpm);
 auto lanes=[NSMutableArray<ClipLane*> array];
 for(NSMutableDictionary *track in project.tracks){
  if(![track[@"kind"] isEqual:@"sample"])continue;
  unsigned index=lanes.count;
  engine.voices[index]=engine.prepareTrack(track);
  [engine.project.tracks addObject:track];
  auto lane=[[ClipLane alloc]initWithFrame:NSMakeRect(0,0,Layout::lane,Layout::row)];
  lane.index=index;
  [lanes addObject:lane];
 }
 if(!lanes.count)return 1;
 engine.published=lanes.count;
 auto space=CGColorSpaceCreateDeviceRGB();
 auto ctx=CGBitmapContextCreate(nullptr,Layout::lane,Layout::row,8,0,space,kCGImageAlphaPremultipliedLast);
 CGColorSpaceRelease(space);
 [NSGraphicsContext saveGraphicsState];
 NSGraphicsContext.currentContext=[NSGraphicsContext graphicsContextWithCGContext:ctx flipped:YES];
 using Clock=std::chrono::steady_clock;
 std::vector<double> ms;
 for(int frame=0;frame<=120;frame++){@autoreleasepool{
  auto start=Clock::now();
  for(ClipLane *lane in lanes)[lane drawRect:lane.bounds];
  CGContextFlush(ctx);
  double elapsed=std::chrono::duration<double,std::milli>(Clock::now()-start).count();
  if(frame)ms.push_back(elapsed);
  else printf("%lu sample lanes, first draw %.3f ms\n",lanes.count,elapsed);
 }}
 std::sort(ms.begin(),ms.end());
 printf("120 forced repaints, median %.3f ms, p95 %.3f ms\n",ms[60],ms[113]);
 [NSGraphicsContext restoreGraphicsState];
 CGContextRelease(ctx);
 engine.shutdown();
}}
