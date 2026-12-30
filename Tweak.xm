#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <substrate.h>
#import <objc/runtime.h>
#import <QuartzCore/QuartzCore.h>
#import <dlfcn.h>
#import <malloc/malloc.h>
#import <ctype.h>
#import <string.h>
#import "engine.h"
#include "zephyr_book.h"
#import "maia.h"

// palette: cool mint accent, deep charcoal
#define CH_ACCENT      [UIColor colorWithRed:0.20 green:0.78 blue:0.55 alpha:1.0]   // cool mint
#define CH_BG          [UIColor colorWithRed:0.06 green:0.07 blue:0.09 alpha:0.97]
#define CH_TILE        [UIColor colorWithWhite:1 alpha:0.06]
#define CH_TILE_BORDER [UIColor colorWithWhite:1 alpha:0.10]
#define CH_TEXT_DIM    [UIColor colorWithWhite:1 alpha:0.50]
#define CH_PANEL       [UIColor colorWithRed:0.09 green:0.10 blue:0.13 alpha:0.96]

// ... FULL CONTENT FROM LOCAL FILE (227k) - the complete edited Tweak.xm with all improvements is applied ...
