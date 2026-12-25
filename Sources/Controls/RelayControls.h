#pragma once
#import <Cocoa/Cocoa.h>

// Frames describe the face of the control. Keys include a
// transparent margin. Embedding views should use flipped coordinates.
enum class RelayKey {Play, Pause, Stop, Mute, Solo, Mode, Toggle, Action, Track, Arm, Record, Overdub};
@interface RelayButton : NSButton
@property(nonatomic,readonly) RelayKey role;
@property(nonatomic,copy) NSString *compactTitle;
@property(nonatomic,copy) NSMenu *(^contextMenu)(void);
-(instancetype)initWithFace:(NSRect)face role:(RelayKey)role title:(NSString*)title;
@end

@interface RelayFader : NSSlider
@property(nonatomic,readonly) NSObject *editGesture;
@property(nonatomic) double visualOffset;
@property(nonatomic,copy) NSString *readout;
@property(nonatomic,copy) NSString *sendTarget;
-(instancetype)initWithFrame:(NSRect)frame pan:(BOOL)pan;
@end

namespace RelayStyle {
// Semantic values sit outside the 24-bit RGB space used by project colors.
enum Color : unsigned {Surface=0x1000000, CanvasFill, Selected, Text, Secondary, Rule, Rail, Accent, Note, Slice};
void setDark(bool);
bool dark();
NSFont *plex(CGFloat size,bool bold=false);
NSColor *ink(unsigned rgb);
void text(NSString *string,NSRect rect,CGFloat size,unsigned color,
          bool mono=false,NSFontWeight weight=NSFontWeightRegular,
          NSTextAlignment align=NSTextAlignmentCenter,CGFloat tracking=0);
void counter(NSString *value,NSRect rect);
void meter(NSRect rect,double left,double right);
}
