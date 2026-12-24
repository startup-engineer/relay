#pragma once
#import <Foundation/Foundation.h>

// Project colors are sRGB, independent of the window appearance.
namespace TrackColors {
constexpr unsigned palette[][10]={
 {0xf3d4cf,0xf5dec9,0xf3e7bc,0xdde8c6,0xc9e5d4,0xc0e3df,0xc8dfe9,0xd1daf0,0xddd5ed,0xe7d0df},
 {0xebb6b0,0xecc3a4,0xe9d699,0xc6d8a5,0xa9d5bc,0x9fd4cf,0xaacbde,0xb1c2e4,0xc5b7df,0xdab2cc},
 {0xe5928b,0xe3a47d,0xe2c071,0xacc77f,0x84c49e,0x74c6bd,0x87b4ce,0x92a8d7,0xac96ce,0xd18db5},
 {0xc96561,0xc98150,0xc79e42,0x86a559,0x55a278,0x3e9d98,0x588fac,0x627fb8,0x8868ad,0xaa628e},
 {0x964249,0x995331,0x8b6d2a,0x597539,0x327356,0x256e70,0x36607c,0x42598b,0x634e8c,0x83476f},
 {0xf1f2f3,0xdde0e2,0xc8cccf,0xb6babd,0x9fa4a9,0x878c91,0x707579,0x575c61,0x3c4044,0x24272a}
};
inline bool valid(id value){
 if(![value isKindOfClass:NSString.class]||[value length]!=7||![value hasPrefix:@"#"])return false;
 for(int i=1;i<7;i++){
  auto c=[value characterAtIndex:i];
  if(!(c>='0'&&c<='9')&&!(c>='a'&&c<='f')&&!(c>='A'&&c<='F'))return false;
 }
 return true;
}
inline unsigned rgb(NSString *hex){return unsigned(strtoul(hex.UTF8String+1,nullptr,16));}
inline NSString *hex(unsigned color){return [NSString stringWithFormat:@"#%06X",color];}
inline unsigned base(NSDictionary *row){
 if(row[@"color"])return rgb(row[@"color"]);
 // Stable across renaming, reordering and reopening.
 unsigned hash=0;
 NSString *key=row[@"id"];
 for(NSUInteger i=0;i<key.length;i++)hash=31*hash+[key characterAtIndex:i];
 constexpr unsigned defaults[]={0xd1e1eb,0xaedbd6,0x8bb5cf,0xc5dce6,0x80c8be,0xa7c6d8};
 return defaults[hash%6];
}
inline unsigned foreground(unsigned color){
 return ((color>>16)*299+((color>>8)&255)*587+(color&255)*114)<145000?0xffffff:0x20242a;
}
}
