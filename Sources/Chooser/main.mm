// AppKit synchronously connects to the system panel service, even when
// presenting a sheet. This helper owns only a chooser, never a Relay session.
#import <Cocoa/Cocoa.h>
#include <limits.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

int main(int argc,char **argv){@autoreleasepool{
 if(argc!=3)return 2;
 NSString *kind=@(argv[1]);
 bool project=[kind isEqual:@"project"];
 if(!project&&![kind isEqual:@"sample"])return 2;
 pid_t parent=getppid();
 if(parent<=1)return 1;
 auto watcher=dispatch_source_create(DISPATCH_SOURCE_TYPE_PROC,parent,DISPATCH_PROC_EXIT,dispatch_get_main_queue());
 if(watcher){
  dispatch_source_set_event_handler(watcher,^{[NSApp terminate:nil];});
  dispatch_resume(watcher);
 }
 [NSApplication sharedApplication];
 [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
 [NSApp finishLaunching];
 NSOpenPanel *panel=[NSOpenPanel openPanel];
 panel.title=project?@"Open Relay Project":@"Add Sample";
 panel.allowedContentTypes=project?@[[UTType typeWithFilenameExtension:@"relayproject"]]:
    @[UTTypeWAV,UTTypeAIFF,[UTType typeWithFilenameExtension:@"caf"]];
 if(*argv[2])panel.directoryURL=[NSURL fileURLWithPath:@(argv[2]) isDirectory:YES];
 [NSApp activateIgnoringOtherApps:YES];
 if([panel runModal]==NSModalResponseOK){
  NSData *path=[panel.URL.path dataUsingEncoding:NSUTF8StringEncoding];
  if(!path.length||path.length>=PATH_MAX)return 1;
  [NSFileHandle.fileHandleWithStandardOutput writeData:path];
 }
 if(watcher)dispatch_source_cancel(watcher);
 return 0;
}}
