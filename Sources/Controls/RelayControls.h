#pragma once
#import <Cocoa/Cocoa.h>

// Frames describe the face of the control. Keys include a
// transparent margin. Embedding views should use flipped coordinates.
enum class RelayKey {Play, Pause, Stop, Mute, Solo, Mode, Toggle, Action, Track};
@interface RelayButton : NSButton
@property(nonatomic,readonly) RelayKey role;
@property(nonatomic,copy) NSString *trackNumber;
-(instancetype)initWithFace:(NSRect)face role:(RelayKey)role title:(NSString*)title;
@end

@interface RelayFader : NSSlider
@property(nonatomic) double visualOffset;
-(instancetype)initWithFrame:(NSRect)frame pan:(BOOL)pan;
@end

namespace RelayStyle {
NSColor *ink(unsigned rgb);
void text(NSString *string,NSRect rect,CGFloat size,unsigned color,
          bool mono=false,NSFontWeight weight=NSFontWeightRegular,
          NSTextAlignment align=NSTextAlignmentCenter,CGFloat tracking=0);
void counter(NSString *value,NSRect rect);
void meter(NSRect rect,double left,double right);
}
