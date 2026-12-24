// One outstanding chooser. The helper sends a single UTF-8 path, or EOF
// on cancellation. Keep the host responsive while macOS starts the panel.
static NSTask *fileChooser;
static void chooseFile(NSString *kind,void (^accept)(NSString *)){
 if(fileChooser||mainWindow.attachedSheet)return;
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
 NSError *error=nil;
 if(![task launchAndReturnError:&error]){alert(error.localizedDescription);return;}
 fileChooser=task;uiStats.mark(@"picker opened",CACurrentMediaTime());
 dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
  @autoreleasepool{
   NSData *data=[pipe.fileHandleForReading readDataToEndOfFile];
   [task waitUntilExit];
   NSString *path=[[NSString alloc]initWithData:data encoding:NSUTF8StringEncoding];
   dispatch_async(dispatch_get_main_queue(),^{
    fileChooser=nil;uiStats.mark(@"picker returned",CACurrentMediaTime());
    [NSApp activateIgnoringOtherApps:YES];
    if(task.terminationStatus||!path){alert(@"Could not open file chooser");return;}
    if(!path.length)return;
    [NSUserDefaults.standardUserDefaults setObject:path.stringByDeletingLastPathComponent forKey:key];
    accept(path);
   });
  }
 });
}
