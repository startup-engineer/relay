// One panel at a time. The helper returns a single bounded UTF-8 path or
// zero bytes on cancel, so completion needs no waiting worker or polling.
static NSTask *fileChooser;

static void chooseFile(NSString *kind,void (^accept)(NSString *)){
 if(!canStartImport()||mainWindow.attachedSheet)return;
 NSURL *helper=[NSBundle.mainBundle.bundleURL URLByAppendingPathComponent:@"Contents/Helpers/RelayChooser.app"];
 NSURL *url=[NSBundle bundleWithURL:helper].executableURL;
 if(!url){alert(@"RelayChooser is missing. Rebuild the application bundle.");return;}

 NSString *key=[@"lastDirectory." stringByAppendingString:kind];
 NSString *dir=[NSUserDefaults.standardUserDefaults stringForKey:key];
 if([kind isEqual:@"project"]&&currentPath)dir=currentPath.stringByDeletingLastPathComponent;
 NSTask *task=[NSTask new];
 task.executableURL=url;
 task.arguments=@[kind,dir?:@""];
 NSPipe *pipe=[NSPipe pipe];
 task.standardOutput=pipe;
 task.terminationHandler=^(NSTask *finished){
  NSData *data=[pipe.fileHandleForReading readDataToEndOfFile];
  NSString *path=[[NSString alloc]initWithData:data encoding:NSUTF8StringEncoding];
  dispatch_async(dispatch_get_main_queue(),^{
   if(finished!=fileChooser)return;
   fileChooser=nil;
   updateDeviceControls();
   uiStats.mark(@"picker returned",CACurrentMediaTime());
   [NSApp activateIgnoringOtherApps:YES];
   if(finished.terminationStatus||!path){alert(@"Could not open file chooser");return;}
   if(!path.length)return;
   [NSUserDefaults.standardUserDefaults setObject:path.stringByDeletingLastPathComponent forKey:key];
   accept(path);
  });
 };
 NSError *error=nil;
 if(![task launchAndReturnError:&error]){alert(error.localizedDescription);return;}
 fileChooser=task;
 updateDeviceControls();
 uiStats.mark(@"picker opened",CACurrentMediaTime());
}
