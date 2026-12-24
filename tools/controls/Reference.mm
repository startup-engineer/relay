// Offline reference renderer, linked only by the preview target.
#import <WebKit/WebKit.h>
@interface Renderer:NSObject<WKNavigationDelegate>
@end
@implementation Renderer
-(void)webView:(WKWebView*)view didFinishNavigation:(WKNavigation*)navigation{
 [view takeSnapshotWithConfiguration:nil completionHandler:^(NSImage *image,NSError *err){
  if(!image){NSLog(@"%@",err);exit(1);}
  NSBitmapImageRep *bitmap=[NSBitmapImageRep imageRepWithData:image.TIFFRepresentation];
  if(![[bitmap representationUsingType:NSBitmapImageFileTypePNG properties:@{}]
       writeToFile:@"build/reference.png" atomically:YES])exit(1);
  exit(0);
 }];
}
@end
int main(){@autoreleasepool{
 [NSApplication sharedApplication];
 auto renderer=[Renderer new];
 auto view=[[WKWebView alloc]initWithFrame:NSMakeRect(0,0,380,390)];
 view.navigationDelegate=renderer;
 auto html=[NSString stringWithContentsOfFile:@"build/reference.html" encoding:NSUTF8StringEncoding error:nil];
 if(!html)return 1;
 [view loadHTMLString:html baseURL:nil];
 dispatch_after(dispatch_time(DISPATCH_TIME_NOW,15*NSEC_PER_SEC),dispatch_get_main_queue(),^{exit(2);});
 [NSApp run];
 return 0;
}}
