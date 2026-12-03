// Copyright 2026 The Chromium Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#import "chrome/browser/ui/views/frame/light_native_settings_controller.h"

#import <AppKit/AppKit.h>
#import <QuartzCore/QuartzCore.h>

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <string>
#include <vector>

#include "base/files/file_path.h"
#include "base/memory/raw_ptr.h"
#include "base/strings/string_util.h"
#include "base/strings/sys_string_conversions.h"
#include "base/strings/utf_string_conversions.h"
#include "chrome/app/chrome_command_ids.h"
#include "chrome/browser/browser_process.h"
#include "chrome/browser/profiles/profile.h"
#include "chrome/browser/search_engines/template_url_service_factory.h"
#include "chrome/browser/themes/theme_service.h"
#include "chrome/browser/themes/theme_service_factory.h"
#include "chrome/browser/ui/browser_commands.h"
#include "chrome/browser/ui/browser_window/public/browser_window_interface.h"
#include "chrome/browser/ui/views/frame/light_tab_containers_mac.h"
#include "chrome/common/pref_names.h"
#include "components/omnibox/browser/omnibox_prefs.h"
#include "components/prefs/pref_service.h"
#include "components/search_engines/template_url.h"
#include "components/search_engines/template_url_service.h"
#import "ui/base/cocoa/macos27_sdk.h"

#if !defined(__has_feature) || !__has_feature(objc_arc)
#error "This file requires ARC support."
#endif

namespace {

constexpr CGFloat kSettingsSidebarWidth = 232.0;
constexpr CGFloat kContentMaxWidth = 560.0;

NSImage* SettingsSymbol(NSString* name, CGFloat size, NSFontWeight weight) {
  NSImage* img = [NSImage imageWithSystemSymbolName:name
                           accessibilityDescription:nil];
  if (!img) {
    return nil;
  }
  NSImageSymbolConfiguration* cfg =
      [NSImageSymbolConfiguration configurationWithPointSize:size weight:weight];
  return [img imageWithSymbolConfiguration:cfg];
}

void PostLightSettingsChanged() {
  [NSNotificationCenter.defaultCenter
      postNotificationName:@"LightSettingsDidChangeNotification"
                    object:nil];
}

bool UDGetBool(NSString* key, bool fallback);
double UDGetDouble(NSString* key, double fallback);
NSInteger UDGetInt(NSString* key, NSInteger fallback);

double DefaultGlassClearancePct() {
  return 0.0;
}

void SyncGlassClearanceDefaults() {
  NSUserDefaults* ud = NSUserDefaults.standardUserDefaults;
  NSString* bundleId = NSBundle.mainBundle.bundleIdentifier;
  NSDictionary* appDomain =
      bundleId ? [ud persistentDomainForName:bundleId] : nil;
  BOOL changed = NO;
  if (!appDomain || appDomain[@"NSGlassTintAmount"] != nil) {
    [ud removeObjectForKey:@"NSGlassTintAmount"];
    changed = YES;
  }
  if (!appDomain || appDomain[@"NSGlassDiffusionSetting"] != nil) {
    [ud removeObjectForKey:@"NSGlassDiffusionSetting"];
    changed = YES;
  }
  if (changed) {
    [NSNotificationCenter.defaultCenter
        postNotificationName:@"NSGlassEffectDiffusionDidChangeNotification"
                      object:nil];
  }
}

bool UDGetBool(NSString* key, bool fallback) {
  NSObject* obj = [NSUserDefaults.standardUserDefaults objectForKey:key];
  if ([obj isKindOfClass:[NSNumber class]]) {
    return [(NSNumber*)obj boolValue];
  }
  return fallback;
}

void UDSetBool(NSString* key, bool val) {
  [NSUserDefaults.standardUserDefaults setBool:val forKey:key];
  PostLightSettingsChanged();
}

double UDGetDouble(NSString* key, double fallback) {
  NSObject* obj = [NSUserDefaults.standardUserDefaults objectForKey:key];
  if ([obj isKindOfClass:[NSNumber class]]) {
    return [(NSNumber*)obj doubleValue];
  }
  return fallback;
}

void UDSetDouble(NSString* key, double val) {
  [NSUserDefaults.standardUserDefaults setDouble:val forKey:key];
  PostLightSettingsChanged();
}

NSInteger UDGetInt(NSString* key, NSInteger fallback) {
  NSObject* obj = [NSUserDefaults.standardUserDefaults objectForKey:key];
  if ([obj isKindOfClass:[NSNumber class]]) {
    return [(NSNumber*)obj integerValue];
  }
  return fallback;
}

void UDSetInt(NSString* key, NSInteger val) {
  [NSUserDefaults.standardUserDefaults setInteger:val forKey:key];
  PostLightSettingsChanged();
}

bool PrefGetBool(PrefService* prefs, const char* key, bool fallback) {
  if (!prefs || !prefs->FindPreference(key)) {
    return fallback;
  }
  return prefs->GetBoolean(key);
}

void PrefSetBool(PrefService* prefs, const char* key, bool val) {
  if (prefs && prefs->FindPreference(key)) {
    prefs->SetBoolean(key, val);
  }
}

int PrefGetInt(PrefService* prefs, const char* key, int fallback) {
  if (!prefs || !prefs->FindPreference(key)) {
    return fallback;
  }
  return prefs->GetInteger(key);
}

void PrefSetInt(PrefService* prefs, const char* key, int val) {
  if (prefs && prefs->FindPreference(key)) {
    prefs->SetInteger(key, val);
  }
}

std::string PrefGetString(PrefService* prefs,
                          const char* key,
                          const std::string& fallback) {
  if (!prefs || !prefs->FindPreference(key)) {
    return fallback;
  }
  return prefs->GetString(key);
}

void PrefSetString(PrefService* prefs,
                   const char* key,
                   const std::string& val) {
  if (prefs && prefs->FindPreference(key)) {
    prefs->SetString(key, val);
  }
}

}  // namespace

// -----------------------------------------------------------------------------
// Flipped NSView helper for top-down System Settings scroll layout.
// -----------------------------------------------------------------------------
@interface LightSettingsFlippedView : NSView
@end

@implementation LightSettingsFlippedView
- (BOOL)isFlipped {
  return YES;
}
@end

// -----------------------------------------------------------------------------
// Action wrapper so standard AppKit controls (NSSwitch, NSPopUpButton, etc.)
// can invoke Objective-C blocks cleanly.
// -----------------------------------------------------------------------------
@interface LightControlBlockTarget : NSObject
@property(nonatomic, copy) void (^handler)(id sender);
+ (instancetype)targetWithBlock:(void (^)(id sender))block;
- (void)invoke:(id)sender;
@end

@implementation LightControlBlockTarget
@synthesize handler = _handler;

+ (instancetype)targetWithBlock:(void (^)(id sender))block {
  LightControlBlockTarget* t = [[LightControlBlockTarget alloc] init];
  t.handler = block;
  return t;
}

- (void)invoke:(id)sender {
  if (_handler) {
    _handler(sender);
  }
}
@end

// -----------------------------------------------------------------------------
// Rounded squircle colored icon badge (exactly like macOS System Settings).
// -----------------------------------------------------------------------------
@interface LightSettingsIconBadgeView : NSView
- (instancetype)initWithSymbol:(NSString*)symbol color:(NSColor*)color;
@end

@implementation LightSettingsIconBadgeView {
  NSColor* __strong _color;
  NSImageView* __strong _iconView;
}

- (instancetype)initWithSymbol:(NSString*)symbol color:(NSColor*)color {
  if ((self = [super initWithFrame:NSMakeRect(0, 0, 24, 24)])) {
    _color = color;
    self.wantsLayer = YES;
    _iconView = [[NSImageView alloc] initWithFrame:self.bounds];
    _iconView.image = SettingsSymbol(symbol, 12.5, NSFontWeightSemibold);
    _iconView.contentTintColor = NSColor.whiteColor;
    _iconView.imageScaling = NSImageScaleProportionallyDown;
    _iconView.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [self addSubview:_iconView];
  }
  return self;
}

- (void)drawRect:(NSRect)dirtyRect {
  NSBezierPath* path = [NSBezierPath bezierPathWithRoundedRect:self.bounds
                                                       xRadius:6.0
                                                       yRadius:6.0];
  [_color setFill];
  [path fill];
}

@end

// -----------------------------------------------------------------------------
// Sidebar category row in the left System Settings navigation list.
// -----------------------------------------------------------------------------
@interface LightSettingsSidebarRowView : NSView
@property(nonatomic, assign) NSInteger categoryIndex;
@property(nonatomic, assign) BOOL selected;
@property(nonatomic, copy) void (^onSelect)(NSInteger index);
- (instancetype)initWithTitle:(NSString*)title
                       symbol:(NSString*)symbol
                        color:(NSColor*)color
                        index:(NSInteger)index;
@end

@implementation LightSettingsSidebarRowView {
  LightSettingsIconBadgeView* __strong _badge;
  NSTextField* __strong _label;
  NSTrackingArea* __strong _trackingArea;
  BOOL _hovered;
}

@synthesize categoryIndex = _categoryIndex;
@synthesize selected = _selected;
@synthesize onSelect = _onSelect;

- (BOOL)isFlipped {
  return YES;
}

- (instancetype)initWithTitle:(NSString*)title
                       symbol:(NSString*)symbol
                        color:(NSColor*)color
                        index:(NSInteger)index {
  if ((self = [super initWithFrame:NSZeroRect])) {
    _categoryIndex = index;
    self.wantsLayer = YES;
    _badge = [[LightSettingsIconBadgeView alloc] initWithSymbol:symbol
                                                          color:color];
    [self addSubview:_badge];

    _label = [NSTextField labelWithString:title];
    _label.font = [NSFont systemFontOfSize:13.0 weight:NSFontWeightRegular];
    _label.lineBreakMode = NSLineBreakByTruncatingTail;
    [self addSubview:_label];
  }
  return self;
}

- (void)setSelected:(BOOL)selected {
  _selected = selected;
  _label.font = [NSFont
      systemFontOfSize:13.0
                weight:selected ? NSFontWeightMedium : NSFontWeightRegular];
  _label.textColor = selected ? NSColor.whiteColor : NSColor.labelColor;
  [self setNeedsDisplay:YES];
}

- (void)layout {
  [super layout];
  CGFloat h = self.bounds.size.height;
  CGFloat w = self.bounds.size.width;
  _badge.frame = NSMakeRect(8.0, std::floor((h - 22.0) * 0.5), 22.0, 22.0);
  NSSize fit = [_label sizeThatFits:NSMakeSize(300.0, h)];
  _label.frame =
      NSMakeRect(38.0, std::floor((h - fit.height) * 0.5),
                 std::max<CGFloat>(0.0, w - 46.0), std::ceil(fit.height));
}

- (void)updateTrackingAreas {
  [super updateTrackingAreas];
  if (_trackingArea) {
    [self removeTrackingArea:_trackingArea];
  }
  _trackingArea = [[NSTrackingArea alloc]
      initWithRect:self.bounds
           options:(NSTrackingMouseEnteredAndExited | NSTrackingActiveAlways |
                    NSTrackingInVisibleRect)
             owner:self
          userInfo:nil];
  [self addTrackingArea:_trackingArea];
}

- (void)mouseEntered:(NSEvent*)event {
  _hovered = YES;
  [self setNeedsDisplay:YES];
}

- (void)mouseExited:(NSEvent*)event {
  _hovered = NO;
  [self setNeedsDisplay:YES];
}

- (void)mouseDown:(NSEvent*)event {
  if (_onSelect) {
    _onSelect(_categoryIndex);
  }
}

- (void)drawRect:(NSRect)dirtyRect {
  if (!_selected && !_hovered) {
    return;
  }
  NSBezierPath* path = [NSBezierPath bezierPathWithRoundedRect:self.bounds
                                                       xRadius:7.0
                                                       yRadius:7.0];
  if (_selected) {
    [[NSColor controlAccentColor] setFill];
  } else {
    [[NSColor.labelColor colorWithAlphaComponent:0.07] setFill];
  }
  [path fill];
}

@end

// -----------------------------------------------------------------------------
// Grouped inset rounded card (macOS System Settings Form group).
// -----------------------------------------------------------------------------
@interface LightSettingsCardView : NSView
@property(nonatomic, copy) void (^onHoverChanged)(BOOL hovered);
@end

@implementation LightSettingsCardView {
  NSTrackingArea* __strong _hoverTrackingArea;
}

@synthesize onHoverChanged = _onHoverChanged;

- (BOOL)isFlipped {
  return YES;
}

- (void)updateTrackingAreas {
  [super updateTrackingAreas];
  if (_hoverTrackingArea) {
    [self removeTrackingArea:_hoverTrackingArea];
    _hoverTrackingArea = nil;
  }
  if (_onHoverChanged) {
    _hoverTrackingArea = [[NSTrackingArea alloc]
        initWithRect:self.bounds
             options:(NSTrackingMouseEnteredAndExited | NSTrackingMouseMoved |
                      NSTrackingActiveAlways | NSTrackingInVisibleRect)
               owner:self
            userInfo:nil];
    [self addTrackingArea:_hoverTrackingArea];
  }
}

- (void)mouseEntered:(NSEvent*)event {
  if (_onHoverChanged) {
    _onHoverChanged(YES);
  }
}

- (void)mouseMoved:(NSEvent*)event {
  if (_onHoverChanged) {
    _onHoverChanged(YES);
  }
}

- (void)mouseExited:(NSEvent*)event {
  if (_onHoverChanged) {
    _onHoverChanged(NO);
  }
}

- (void)drawRect:(NSRect)dirtyRect {
  NSBezierPath* path = [NSBezierPath bezierPathWithRoundedRect:self.bounds
                                                       xRadius:10.0
                                                       yRadius:10.0];
  [[NSColor.labelColor colorWithAlphaComponent:0.045] setFill];
  [path fill];
}

@end

// -----------------------------------------------------------------------------
// Native Liquid Glass Color & Opacity Picker Popover
// Replaces macOS's preset-only NSColorWell popover with a full HSB spectrum,
// hue bar, checkerboard opacity slider, and hex input hosted in Liquid Glass.
// -----------------------------------------------------------------------------
static void DrawFineCheckerboardInRect(NSRect rect, CGFloat cell) {
  NSColor* lightSq = [NSColor colorWithWhite:0.86 alpha:0.65];
  NSColor* darkSq = [NSColor colorWithWhite:0.56 alpha:0.55];
  [lightSq setFill];
  NSRectFill(rect);
  [darkSq setFill];
  int cols = static_cast<int>(std::ceil(rect.size.width / cell));
  int rows = static_cast<int>(std::ceil(rect.size.height / cell));
  for (int r = 0; r < rows; ++r) {
    for (int c = 0; c < cols; ++c) {
      if (((r + c) & 1) == 0) {
        continue;
      }
      NSRect sq = NSMakeRect(rect.origin.x + c * cell,
                             rect.origin.y + r * cell, cell, cell);
      NSRectFill(NSIntersectionRect(sq, rect));
    }
  }
}

@interface LightColorSwatchPillView : NSView
@property(nonatomic, strong) NSColor* color;
@property(nonatomic, copy) void (^onClick)(LightColorSwatchPillView* sender);
@end

@implementation LightColorSwatchPillView
@synthesize color = _color;
@synthesize onClick = _onClick;

- (BOOL)isFlipped {
  return YES;
}

- (void)setColor:(NSColor*)color {
  _color = color;
  [self setNeedsDisplay:YES];
}

- (void)mouseDown:(NSEvent*)event {
  if (_onClick) {
    _onClick(self);
  }
}

- (void)drawRect:(NSRect)dirtyRect {
  NSRect b = NSInsetRect(self.bounds, 0.5, 0.5);
  NSBezierPath* path =
      [NSBezierPath bezierPathWithRoundedRect:b xRadius:7.0 yRadius:7.0];
  [NSGraphicsContext saveGraphicsState];
  [path addClip];
  DrawFineCheckerboardInRect(b, 4.5);
  if (_color) {
    [_color setFill];
    NSRectFillUsingOperation(b, NSCompositingOperationSourceOver);
  }
  [NSGraphicsContext restoreGraphicsState];
  [[NSColor.labelColor colorWithAlphaComponent:0.26] setStroke];
  path.lineWidth = 1.0;
  [path stroke];
}
@end

@interface LightColorSpectrumView : NSView
@property(nonatomic, assign) CGFloat hue;
@property(nonatomic, assign) CGFloat saturation;
@property(nonatomic, assign) CGFloat brightness;
@property(nonatomic, copy) void (^onPick)(CGFloat sat, CGFloat bri);
@end

@implementation LightColorSpectrumView
@synthesize hue = _hue;
@synthesize saturation = _saturation;
@synthesize brightness = _brightness;
@synthesize onPick = _onPick;

- (BOOL)isFlipped {
  return YES;
}

- (void)handleEvent:(NSEvent*)event {
  NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
  CGFloat w = std::max<CGFloat>(1.0, self.bounds.size.width);
  CGFloat h = std::max<CGFloat>(1.0, self.bounds.size.height);
  _saturation = std::clamp<CGFloat>(p.x / w, 0.0, 1.0);
  _brightness = std::clamp<CGFloat>(1.0 - (p.y / h), 0.0, 1.0);
  [self setNeedsDisplay:YES];
  if (_onPick) {
    _onPick(_saturation, _brightness);
  }
}

- (void)mouseDown:(NSEvent*)event {
  [self handleEvent:event];
}

- (void)mouseDragged:(NSEvent*)event {
  [self handleEvent:event];
}

- (void)drawRect:(NSRect)dirtyRect {
  NSRect b = self.bounds;
  NSBezierPath* clip =
      [NSBezierPath bezierPathWithRoundedRect:b xRadius:10.0 yRadius:10.0];
  [NSGraphicsContext saveGraphicsState];
  [clip addClip];

  NSColor* pureHue = [NSColor colorWithHue:_hue
                                saturation:1.0
                                brightness:1.0
                                     alpha:1.0];
  NSGradient* satGrad =
      [[NSGradient alloc] initWithStartingColor:NSColor.whiteColor
                                    endingColor:pureHue];
  [satGrad drawFromPoint:NSMakePoint(b.origin.x, b.origin.y)
                 toPoint:NSMakePoint(NSMaxX(b), b.origin.y)
                 options:0];

  NSGradient* briGrad = [[NSGradient alloc]
      initWithStartingColor:[NSColor colorWithWhite:0.0 alpha:0.0]
                endingColor:[NSColor colorWithWhite:0.0 alpha:1.0]];
  // Top (y = 0 in flipped view) is bright (transparent black), bottom is black.
  [briGrad drawFromPoint:NSMakePoint(b.origin.x, b.origin.y)
                 toPoint:NSMakePoint(b.origin.x, NSMaxY(b))
                 options:0];

  CGFloat kx = std::clamp<CGFloat>(_saturation * b.size.width, 7.0,
                                   b.size.width - 7.0);
  CGFloat ky = std::clamp<CGFloat>((1.0 - _brightness) * b.size.height, 7.0,
                                   b.size.height - 7.0);
  NSRect knobRect = NSMakeRect(kx - 7.0, ky - 7.0, 14.0, 14.0);
  NSBezierPath* outer = [NSBezierPath bezierPathWithOvalInRect:knobRect];
  [[NSColor colorWithWhite:0.0 alpha:0.35] setStroke];
  outer.lineWidth = 3.2;
  [outer stroke];

  NSColor* cur = [NSColor colorWithHue:_hue
                            saturation:_saturation
                            brightness:_brightness
                                 alpha:1.0];
  [cur setFill];
  [outer fill];
  [NSColor.whiteColor setStroke];
  outer.lineWidth = 2.0;
  [outer stroke];

  [NSGraphicsContext restoreGraphicsState];

  NSBezierPath* border =
      [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(b, 0.5, 0.5)
                                      xRadius:9.5
                                      yRadius:9.5];
  [[NSColor.labelColor colorWithAlphaComponent:0.18] setStroke];
  border.lineWidth = 1.0;
  [border stroke];
}
@end

@interface LightHueSliderBarView : NSView
@property(nonatomic, assign) CGFloat hue;
@property(nonatomic, copy) void (^onPick)(CGFloat hue);
@end

@implementation LightHueSliderBarView
@synthesize hue = _hue;
@synthesize onPick = _onPick;

- (BOOL)isFlipped {
  return YES;
}

- (void)handleEvent:(NSEvent*)event {
  NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
  CGFloat pad = 7.0;
  CGFloat span = std::max<CGFloat>(1.0, self.bounds.size.width - pad * 2.0);
  _hue = std::clamp<CGFloat>((p.x - pad) / span, 0.0, 1.0);
  [self setNeedsDisplay:YES];
  if (_onPick) {
    _onPick(_hue);
  }
}

- (void)mouseDown:(NSEvent*)event {
  [self handleEvent:event];
}

- (void)mouseDragged:(NSEvent*)event {
  [self handleEvent:event];
}

- (void)drawRect:(NSRect)dirtyRect {
  NSRect track = NSMakeRect(0.0, 1.0, self.bounds.size.width,
                            std::max<CGFloat>(8.0, self.bounds.size.height - 2.0));
  CGFloat r = track.size.height * 0.5;
  NSBezierPath* pill =
      [NSBezierPath bezierPathWithRoundedRect:track xRadius:r yRadius:r];
  [NSGraphicsContext saveGraphicsState];
  [pill addClip];
  NSArray<NSColor*>* stops = @[
    [NSColor colorWithHue:0.000 saturation:1.0 brightness:1.0 alpha:1.0],
    [NSColor colorWithHue:0.167 saturation:1.0 brightness:1.0 alpha:1.0],
    [NSColor colorWithHue:0.333 saturation:1.0 brightness:1.0 alpha:1.0],
    [NSColor colorWithHue:0.500 saturation:1.0 brightness:1.0 alpha:1.0],
    [NSColor colorWithHue:0.667 saturation:1.0 brightness:1.0 alpha:1.0],
    [NSColor colorWithHue:0.833 saturation:1.0 brightness:1.0 alpha:1.0],
    [NSColor colorWithHue:1.000 saturation:1.0 brightness:1.0 alpha:1.0],
  ];
  const CGFloat locs[7] = {0.0, 0.167, 0.333, 0.500, 0.667, 0.833, 1.0};
  NSGradient* grad =
      [[NSGradient alloc] initWithColors:stops
                             atLocations:locs
                              colorSpace:NSColorSpace.sRGBColorSpace];
  [grad drawInRect:track angle:0.0];
  [NSGraphicsContext restoreGraphicsState];

  [[NSColor.labelColor colorWithAlphaComponent:0.18] setStroke];
  pill.lineWidth = 0.75;
  [pill stroke];

  CGFloat pad = 7.0;
  CGFloat span = std::max<CGFloat>(1.0, self.bounds.size.width - pad * 2.0);
  CGFloat kx = pad + _hue * span;
  CGFloat ky = self.bounds.size.height * 0.5;
  NSBezierPath* knob =
      [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(kx - 7.0, ky - 7.0, 14.0, 14.0)];
  [[NSColor colorWithWhite:0.0 alpha:0.30] setStroke];
  knob.lineWidth = 2.8;
  [knob stroke];
  [[NSColor colorWithHue:_hue saturation:1.0 brightness:1.0 alpha:1.0] setFill];
  [knob fill];
  [NSColor.whiteColor setStroke];
  knob.lineWidth = 2.0;
  [knob stroke];
}
@end

@interface LightOpacitySliderBarView : NSView
@property(nonatomic, strong) NSColor* baseColor;
@property(nonatomic, assign) CGFloat opacityValue;
@property(nonatomic, copy) void (^onPick)(CGFloat opacity);
@end

@implementation LightOpacitySliderBarView
@synthesize baseColor = _baseColor;
@synthesize opacityValue = _opacityValue;
@synthesize onPick = _onPick;

- (BOOL)isFlipped {
  return YES;
}

- (void)handleEvent:(NSEvent*)event {
  NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
  CGFloat pad = 7.0;
  CGFloat span = std::max<CGFloat>(1.0, self.bounds.size.width - pad * 2.0);
  _opacityValue = std::clamp<CGFloat>((p.x - pad) / span, 0.0, 1.0);
  [self setNeedsDisplay:YES];
  if (_onPick) {
    _onPick(_opacityValue);
  }
}

- (void)mouseDown:(NSEvent*)event {
  [self handleEvent:event];
}

- (void)mouseDragged:(NSEvent*)event {
  [self handleEvent:event];
}

- (void)drawRect:(NSRect)dirtyRect {
  NSRect track = NSMakeRect(0.0, 1.0, self.bounds.size.width,
                            std::max<CGFloat>(8.0, self.bounds.size.height - 2.0));
  CGFloat r = track.size.height * 0.5;
  NSBezierPath* pill =
      [NSBezierPath bezierPathWithRoundedRect:track xRadius:r yRadius:r];
  [NSGraphicsContext saveGraphicsState];
  [pill addClip];
  DrawFineCheckerboardInRect(track, 4.5);
  NSColor* rgb =
      [(_baseColor ?: NSColor.whiteColor)
          colorUsingColorSpace:NSColorSpace.sRGBColorSpace]
          ?: NSColor.whiteColor;
  NSGradient* grad = [[NSGradient alloc]
      initWithStartingColor:[rgb colorWithAlphaComponent:0.0]
                endingColor:[rgb colorWithAlphaComponent:1.0]];
  [grad drawInRect:track angle:0.0];
  [NSGraphicsContext restoreGraphicsState];

  [[NSColor.labelColor colorWithAlphaComponent:0.18] setStroke];
  pill.lineWidth = 0.75;
  [pill stroke];

  CGFloat pad = 7.0;
  CGFloat span = std::max<CGFloat>(1.0, self.bounds.size.width - pad * 2.0);
  CGFloat kx = pad + _opacityValue * span;
  CGFloat ky = self.bounds.size.height * 0.5;
  NSBezierPath* knob =
      [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(kx - 7.0, ky - 7.0, 14.0, 14.0)];
  [[NSColor colorWithWhite:0.0 alpha:0.30] setStroke];
  knob.lineWidth = 2.8;
  [knob stroke];
  [[rgb colorWithAlphaComponent:std::max<CGFloat>(0.25, _opacityValue)] setFill];
  [knob fill];
  [NSColor.whiteColor setStroke];
  knob.lineWidth = 2.0;
  [knob stroke];
}
@end

@interface LightGlassColorPickerPanel : NSPanel
@end

@implementation LightGlassColorPickerPanel
- (BOOL)canBecomeKeyWindow {
  return YES;
}
@end

@interface LightGlassColorPickerPopover : NSObject <NSTextFieldDelegate>
@property(nonatomic, readonly) NSPanel* panel;
@property(nonatomic, readonly) BOOL isVisible;
@property(nonatomic, copy) void (^onColorChanged)(CGFloat r,
                                                  CGFloat g,
                                                  CGFloat b,
                                                  CGFloat alpha);
- (void)showRelativeToView:(NSView*)anchorView
                         r:(CGFloat)r
                         g:(CGFloat)g
                         b:(CGFloat)b
                     alpha:(CGFloat)alpha;
- (void)updateColorR:(CGFloat)r g:(CGFloat)g b:(CGFloat)b alpha:(CGFloat)alpha;
- (void)dismiss;
@end

@implementation LightGlassColorPickerPopover {
  LightGlassColorPickerPanel* __strong _panel;
  LightColorSpectrumView* __strong _spectrumView;
  LightHueSliderBarView* __strong _hueBar;
  LightOpacitySliderBarView* __strong _opacityBar;
  NSTextField* __strong _opacityReadout;
  LightColorSwatchPillView* __strong _previewPill;
  NSTextField* __strong _hexField;
  id __strong _localMonitor;
  id __strong _globalMonitor;
  CGFloat _hue;
  CGFloat _sat;
  CGFloat _bri;
  CGFloat _alpha;
}

@synthesize panel = _panel;
@synthesize onColorChanged = _onColorChanged;

- (BOOL)isVisible {
  return _panel && _panel.isVisible;
}

- (void)dealloc {
  [self dismiss];
}

- (void)buildPanelIfNeeded {
  if (_panel) {
    return;
  }
  constexpr CGFloat kW = 252.0;
  constexpr CGFloat kH = 262.0;
  _panel = [[LightGlassColorPickerPanel alloc]
      initWithContentRect:NSMakeRect(0, 0, kW, kH)
                styleMask:(NSWindowStyleMaskBorderless |
                           NSWindowStyleMaskNonactivatingPanel)
                  backing:NSBackingStoreBuffered
                    defer:NO];
  _panel.opaque = NO;
  _panel.backgroundColor = NSColor.clearColor;
  _panel.hasShadow = YES;
  _panel.level = NSFloatingWindowLevel;
  _panel.hidesOnDeactivate = NO;
  _panel.releasedWhenClosed = NO;

  NSView* root = [[LightSettingsFlippedView alloc]
      initWithFrame:NSMakeRect(0, 0, kW, kH)];
  root.wantsLayer = YES;
  _panel.contentView = root;

  NSView* host = nil;
  if (@available(macOS 26.0, *)) {
    NSGlassEffectView* glass =
        [[NSGlassEffectView alloc] initWithFrame:root.bounds];
    glass.style = NSGlassEffectViewStyleRegular;
    glass.cornerRadius = 16.0;
    glass.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    LightSettingsFlippedView* inner =
        [[LightSettingsFlippedView alloc] initWithFrame:glass.bounds];
    inner.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    glass.contentView = inner;
    [root addSubview:glass];
    host = inner;
  } else {
    NSVisualEffectView* vfx =
        [[NSVisualEffectView alloc] initWithFrame:root.bounds];
    vfx.material = NSVisualEffectMaterialPopover;
    vfx.blendingMode = NSVisualEffectBlendingModeBehindWindow;
    vfx.state = NSVisualEffectStateActive;
    vfx.wantsLayer = YES;
    vfx.layer.cornerRadius = 16.0;
    vfx.layer.masksToBounds = YES;
    vfx.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    LightSettingsFlippedView* inner =
        [[LightSettingsFlippedView alloc] initWithFrame:vfx.bounds];
    inner.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [vfx addSubview:inner];
    [root addSubview:vfx];
    host = inner;
  }

  __weak __typeof(self) weakSelf = self;

  _spectrumView =
      [[LightColorSpectrumView alloc] initWithFrame:NSMakeRect(14, 14, 224, 136)];
  _spectrumView.onPick = ^(CGFloat s, CGFloat b) {
    __strong __typeof(weakSelf) st = weakSelf;
    if (!st) return;
    st->_sat = s;
    st->_bri = b;
    [st syncControlsAndEmit:YES];
  };
  [host addSubview:_spectrumView];

  _hueBar =
      [[LightHueSliderBarView alloc] initWithFrame:NSMakeRect(14, 160, 224, 16)];
  _hueBar.onPick = ^(CGFloat h) {
    __strong __typeof(weakSelf) st = weakSelf;
    if (!st) return;
    st->_hue = h;
    [st syncControlsAndEmit:YES];
  };
  [host addSubview:_hueBar];

  NSTextField* opTitle = [NSTextField labelWithString:@"Opacity"];
  opTitle.font = [NSFont systemFontOfSize:11.5 weight:NSFontWeightMedium];
  opTitle.textColor = NSColor.secondaryLabelColor;
  opTitle.frame = NSMakeRect(15, 184, 100, 15);
  [host addSubview:opTitle];

  _opacityReadout = [NSTextField labelWithString:@"4%"];
  _opacityReadout.font = [NSFont monospacedDigitSystemFontOfSize:11.5
                                                          weight:NSFontWeightMedium];
  _opacityReadout.textColor = NSColor.secondaryLabelColor;
  _opacityReadout.alignment = NSTextAlignmentRight;
  _opacityReadout.frame = NSMakeRect(184, 184, 54, 15);
  [host addSubview:_opacityReadout];

  _opacityBar = [[LightOpacitySliderBarView alloc]
      initWithFrame:NSMakeRect(14, 202, 224, 16)];
  _opacityBar.onPick = ^(CGFloat a) {
    __strong __typeof(weakSelf) st = weakSelf;
    if (!st) return;
    st->_alpha = a;
    [st syncControlsAndEmit:YES];
  };
  [host addSubview:_opacityBar];

  _previewPill =
      [[LightColorSwatchPillView alloc] initWithFrame:NSMakeRect(14, 226, 36, 22)];
  [host addSubview:_previewPill];

  _hexField = [[NSTextField alloc] initWithFrame:NSMakeRect(58, 226, 94, 22)];
  _hexField.font = [NSFont monospacedSystemFontOfSize:11.5
                                               weight:NSFontWeightMedium];
  _hexField.alignment = NSTextAlignmentCenter;
  _hexField.bezeled = NO;
  _hexField.bordered = NO;
  _hexField.drawsBackground = YES;
  _hexField.backgroundColor = [NSColor.labelColor colorWithAlphaComponent:0.08];
  _hexField.textColor = NSColor.labelColor;
  _hexField.focusRingType = NSFocusRingTypeNone;
  _hexField.wantsLayer = YES;
  _hexField.layer.cornerRadius = 6.0;
  _hexField.delegate = self;
  [host addSubview:_hexField];

  NSButton* zeroBtn = [NSButton buttonWithTitle:@"None"
                                         target:self
                                         action:@selector(clearOpacityClicked:)];
  zeroBtn.bezelStyle = NSBezelStyleRounded;
  zeroBtn.controlSize = NSControlSizeSmall;
  zeroBtn.font = [NSFont systemFontOfSize:11.5 weight:NSFontWeightMedium];
  zeroBtn.frame = NSMakeRect(160, 226, 78, 22);
  [host addSubview:zeroBtn];
}

- (void)clearOpacityClicked:(id)sender {
  _alpha = 0.0;
  [self syncControlsAndEmit:YES];
}

- (void)syncControlsAndEmit:(BOOL)emit {
  NSColor* rgb = [[NSColor colorWithHue:_hue
                             saturation:_sat
                             brightness:_bri
                                  alpha:1.0]
      colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
  CGFloat r = rgb ? rgb.redComponent : 1.0;
  CGFloat g = rgb ? rgb.greenComponent : 1.0;
  CGFloat b = rgb ? rgb.blueComponent : 1.0;
  NSColor* fullColor =
      [NSColor colorWithSRGBRed:r green:g blue:b alpha:_alpha];

  _spectrumView.hue = _hue;
  _spectrumView.saturation = _sat;
  _spectrumView.brightness = _bri;
  [_spectrumView setNeedsDisplay:YES];

  _hueBar.hue = _hue;
  [_hueBar setNeedsDisplay:YES];

  _opacityBar.baseColor =
      [NSColor colorWithSRGBRed:r green:g blue:b alpha:1.0];
  _opacityBar.opacityValue = _alpha;
  [_opacityBar setNeedsDisplay:YES];

  _opacityReadout.stringValue =
      [NSString stringWithFormat:@"%.0f%%", std::round(_alpha * 100.0)];
  _previewPill.color = fullColor;
  if (_panel.firstResponder != _hexField.currentEditor) {
    _hexField.stringValue = [NSString
        stringWithFormat:@"#%02X%02X%02X",
                         static_cast<int>(std::round(r * 255.0)),
                         static_cast<int>(std::round(g * 255.0)),
                         static_cast<int>(std::round(b * 255.0))];
  }

  if (emit && _onColorChanged) {
    _onColorChanged(r, g, b, _alpha);
  }
}

- (void)updateColorR:(CGFloat)r g:(CGFloat)g b:(CGFloat)b alpha:(CGFloat)alpha {
  NSColor* c = [NSColor colorWithSRGBRed:r green:g blue:b alpha:1.0];
  CGFloat h = 0, s = 0, bri = 1, a = 1;
  [c getHue:&h saturation:&s brightness:&bri alpha:&a];
  if (s > 0.001) {
    _hue = h;
  }
  _sat = s;
  _bri = bri;
  _alpha = std::clamp<CGFloat>(alpha, 0.0, 1.0);
  if (_panel) {
    [self syncControlsAndEmit:NO];
  }
}

- (void)applyHexString:(NSString*)raw {
  NSString* s = [[raw stringByTrimmingCharactersInSet:
                          NSCharacterSet.whitespaceAndNewlineCharacterSet]
      stringByReplacingOccurrencesOfString:@"#"
                                withString:@""];
  if (s.length != 6) {
    [self syncControlsAndEmit:NO];
    return;
  }
  unsigned int val = 0;
  NSScanner* sc = [NSScanner scannerWithString:s];
  if ([sc scanHexInt:&val]) {
    CGFloat r = ((val >> 16) & 0xFF) / 255.0;
    CGFloat g = ((val >> 8) & 0xFF) / 255.0;
    CGFloat b = (val & 0xFF) / 255.0;
    [self updateColorR:r g:g b:b alpha:_alpha];
    [self syncControlsAndEmit:YES];
  } else {
    [self syncControlsAndEmit:NO];
  }
}

- (BOOL)control:(NSControl*)control
               textView:(NSTextView*)textView
    doCommandBySelector:(SEL)commandSelector {
  if (commandSelector == @selector(insertNewline:)) {
    [self applyHexString:_hexField.stringValue];
    [_panel makeFirstResponder:nil];
    return YES;
  }
  if (commandSelector == @selector(cancelOperation:)) {
    [self dismiss];
    return YES;
  }
  return NO;
}

- (void)controlTextDidEndEditing:(NSNotification*)obj {
  if (obj.object == _hexField) {
    [self applyHexString:_hexField.stringValue];
  }
}

- (void)showRelativeToView:(NSView*)anchorView
                         r:(CGFloat)r
                         g:(CGFloat)g
                         b:(CGFloat)b
                     alpha:(CGFloat)alpha {
  if (!anchorView || !anchorView.window) {
    return;
  }
  [self buildPanelIfNeeded];
  [self updateColorR:r g:g b:b alpha:alpha];

  NSRect inWin = [anchorView convertRect:anchorView.bounds toView:nil];
  NSRect inScreen = [anchorView.window convertRectToScreen:inWin];
  NSSize sz = _panel.frame.size;
  CGFloat px = NSMaxX(inScreen) - sz.width;
  CGFloat py = inScreen.origin.y - sz.height - 8.0;

  NSScreen* scr = anchorView.window.screen ?: NSScreen.mainScreen;
  if (scr) {
    NSRect vf = scr.visibleFrame;
    if (py < vf.origin.y + 8.0) {
      py = NSMaxY(inScreen) + 8.0;
    }
    px = std::clamp<CGFloat>(px, vf.origin.x + 8.0,
                             NSMaxX(vf) - sz.width - 8.0);
  }
  [_panel setFrameOrigin:NSMakePoint(std::round(px), std::round(py))];

  if (!_panel.parentWindow) {
    [anchorView.window addChildWindow:_panel ordered:NSWindowAbove];
  }
  _panel.alphaValue = 0.0;
  [_panel orderFront:nil];
  [NSAnimationContext runAnimationGroup:^(NSAnimationContext* ctx) {
    ctx.duration = 0.14;
    ctx.timingFunction =
        [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
    _panel.animator.alphaValue = 1.0;
  }
                      completionHandler:nil];

  [self removeMonitors];
  __weak __typeof(self) weakSelf = self;
  __weak NSView* weakAnchor = anchorView;
  _localMonitor = [NSEvent
      addLocalMonitorForEventsMatchingMask:(NSEventMaskLeftMouseDown |
                                            NSEventMaskRightMouseDown |
                                            NSEventMaskKeyDown)
                                   handler:^NSEvent*(NSEvent* ev) {
                                     __strong __typeof(weakSelf) st = weakSelf;
                                     if (!st || !st.isVisible) {
                                       return ev;
                                     }
                                     if (ev.type == NSEventTypeKeyDown) {
                                       if (ev.keyCode == 53) {  // Esc
                                         [st dismiss];
                                         return nil;
                                       }
                                       return ev;
                                     }
                                     if (ev.window == st->_panel) {
                                       return ev;
                                     }
                                     NSView* anchor = weakAnchor;
                                     if (anchor && ev.window == anchor.window) {
                                       NSPoint pt = [anchor
                                           convertPoint:ev.locationInWindow
                                               fromView:nil];
                                       if (NSPointInRect(pt, anchor.bounds)) {
                                         return ev;
                                       }
                                     }
                                     [st dismiss];
                                     return ev;
                                   }];
  _globalMonitor = [NSEvent
      addGlobalMonitorForEventsMatchingMask:(NSEventMaskLeftMouseDown |
                                             NSEventMaskRightMouseDown)
                                    handler:^(NSEvent* ev) {
                                      [weakSelf dismiss];
                                    }];
}

- (void)removeMonitors {
  if (_localMonitor) {
    [NSEvent removeMonitor:_localMonitor];
    _localMonitor = nil;
  }
  if (_globalMonitor) {
    [NSEvent removeMonitor:_globalMonitor];
    _globalMonitor = nil;
  }
}

- (void)dismiss {
  [self removeMonitors];
  if (_panel) {
    if (_panel.parentWindow) {
      [_panel.parentWindow removeChildWindow:_panel];
    }
    [_panel orderOut:nil];
  }
}

@end

// -----------------------------------------------------------------------------
// Main Native System Settings Window Controller
// -----------------------------------------------------------------------------
@interface LightNativeSettingsWindowController
    : NSObject <NSWindowDelegate, NSSearchFieldDelegate>

@property(nonatomic, readonly) NSWindow* window;

- (instancetype)initWithProfile:(Profile*)profile
                        browser:(BrowserWindowInterface*)browser;
- (void)updateContextWithProfile:(Profile*)profile
                         browser:(BrowserWindowInterface*)browser;
- (void)selectCategoryByTitle:(NSString*)title;
- (void)showWindow;

@end

@implementation LightNativeSettingsWindowController {
  NSWindow* __strong _window;
  raw_ptr<Profile> _profile;
  raw_ptr<BrowserWindowInterface> _browser;

  NSView* __strong _sidebarHost;
  NSSearchField* __strong _searchField;
  NSScrollView* __strong _sidebarScroll;
  LightSettingsFlippedView* __strong _sidebarDoc;
  NSMutableArray<NSDictionary*>* __strong _categories;
  NSMutableArray<LightSettingsSidebarRowView*>* __strong _sidebarRows;
  NSInteger _selectedCategory;

  NSView* __strong _detailPane;
  NSScrollView* __strong _detailScroll;
  LightSettingsFlippedView* __strong _detailDoc;
  NSMutableArray<NSNumber*>* __strong _categorySectionYs;
  BOOL _programmaticScrolling;
  LightSettingsCardView* __weak _sidebarPreviewCard;
  NSTimer* __strong _sidebarPreviewWatchTimer;
  BOOL _sidebarPreviewHovering;
  NSMutableArray<LightControlBlockTarget*>* __strong _retainedTargets;
  LightGlassColorPickerPopover* __strong _glassColorPicker;
  NSString* __strong _editingContainerId;
}

@synthesize window = _window;

- (instancetype)initWithProfile:(Profile*)profile
                        browser:(BrowserWindowInterface*)browser {
  if ((self = [super init])) {
    _profile = profile;
    _browser = browser;
    _retainedTargets = [NSMutableArray array];
    _sidebarRows = [NSMutableArray array];
    _categorySectionYs = [NSMutableArray array];
    _selectedCategory = 0;

    _categories = [@[
      @{
        @"title" : @"Custom",
        @"symbol" : @"sparkles",
        @"color" : NSColor.systemIndigoColor,
        @"keywords" : @"corner radius sidebar blur spring animation log light"
      },
      @{
        @"title" : @"Containers",
        @"symbol" : @"square.stack.3d.up.fill",
        @"color" : NSColor.systemPurpleColor,
        @"keywords" : @"container private isolated tab profile cookies storage"
      },
      @{
        @"title" : @"General",
        @"symbol" : @"gear",
        @"color" : NSColor.systemGrayColor,
        @"keywords" : @"startup restore home page hardware acceleration"
      },
      @{
        @"title" : @"Appearance",
        @"symbol" : @"paintbrush.fill",
        @"color" : NSColor.systemCyanColor,
        @"keywords" : @"theme dark light mode font size url"
      },
      @{
        @"title" : @"Search Engine",
        @"symbol" : @"magnifyingglass",
        @"color" : NSColor.systemBlueColor,
        @"keywords" : @"google duckduckgo bing search omnibox"
      },
      @{
        @"title" : @"Privacy & Security",
        @"symbol" : @"hand.raised.fill",
        @"color" : NSColor.systemBlueColor,
        @"keywords" : @"https safe browsing cookies do not track clear data"
      },
      @{
        @"title" : @"Autofill & Passwords",
        @"symbol" : @"key.fill",
        @"color" : NSColor.systemOrangeColor,
        @"keywords" : @"passwords sign in addresses payment credit cards"
      },
      @{
        @"title" : @"Downloads",
        @"symbol" : @"arrow.down.circle.fill",
        @"color" : NSColor.systemBlueColor,
        @"keywords" : @"download folder directory ask where save"
      },
      @{
        @"title" : @"Performance",
        @"symbol" : @"gauge.with.dots.needle.67percent",
        @"color" : NSColor.systemGreenColor,
        @"keywords" : @"memory saver battery energy efficiency"
      },
      @{
        @"title" : @"Languages",
        @"symbol" : @"globe",
        @"color" : NSColor.systemTealColor,
        @"keywords" : @"spellcheck spelling translate languages"
      },
    ] mutableCopy];

    [self buildWindow];
    [self rebuildDetailPage];
    [self updateSidebarSelectionHighlight:0];
  }
  return self;
}

- (void)dealloc {
  [_glassColorPicker dismiss];
  [NSNotificationCenter.defaultCenter removeObserver:self];
}

- (void)updateContextWithProfile:(Profile*)profile
                         browser:(BrowserWindowInterface*)browser {
  if (profile) {
    _profile = profile;
  }
  if (browser) {
    _browser = browser;
  }
  [self rebuildDetailPage];
}

- (void)showWindow {
  [_window makeKeyAndOrderFront:nil];
  [NSApp activateIgnoringOtherApps:YES];
}

- (void)buildWindow {
  NSRect initialRect = NSMakeRect(0, 0, 780, 580);
  NSWindowStyleMask style =
      NSWindowStyleMaskTitled | NSWindowStyleMaskClosable |
      NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable |
      NSWindowStyleMaskFullSizeContentView;
  _window = [[NSWindow alloc] initWithContentRect:initialRect
                                        styleMask:style
                                          backing:NSBackingStoreBuffered
                                            defer:NO];
  _window.title = @"Settings";
  _window.titleVisibility = NSWindowTitleHidden;
  _window.titlebarAppearsTransparent = YES;
  _window.releasedWhenClosed = NO;
  _window.minSize = NSMakeSize(660, 440);
  _window.delegate = self;
  [_window center];

  NSView* root = _window.contentView;
  root.wantsLayer = YES;

  // Left sidebar with macOS 26 Liquid Glass / VisualEffect material.
  if (@available(macOS 26.0, *)) {
    NSGlassEffectView* glass = [[NSGlassEffectView alloc]
        initWithFrame:NSMakeRect(0, 0, kSettingsSidebarWidth, 580)];
    glass.style = NSGlassEffectViewStyleRegular;
    glass.cornerRadius = 0.0;
    glass.autoresizingMask = NSViewMaxXMargin | NSViewHeightSizable;
    NSView* inner = [[NSView alloc] initWithFrame:glass.bounds];
    inner.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    glass.contentView = inner;
    [root addSubview:glass];
    _sidebarHost = inner;
  } else {
    NSVisualEffectView* vfx = [[NSVisualEffectView alloc]
        initWithFrame:NSMakeRect(0, 0, kSettingsSidebarWidth, 580)];
    vfx.material = NSVisualEffectMaterialSidebar;
    vfx.blendingMode = NSVisualEffectBlendingModeBehindWindow;
    vfx.state = NSVisualEffectStateFollowsWindowActiveState;
    vfx.autoresizingMask = NSViewMaxXMargin | NSViewHeightSizable;
    [root addSubview:vfx];
    _sidebarHost = vfx;
  }

  // Search field at top of sidebar (below traffic lights).
  _searchField = [[NSSearchField alloc] initWithFrame:NSZeroRect];
  _searchField.placeholderString = @"Search";
  _searchField.font = [NSFont systemFontOfSize:12.5];
  _searchField.delegate = self;
  [_sidebarHost addSubview:_searchField];

  _sidebarScroll = [[NSScrollView alloc] initWithFrame:NSZeroRect];
  _sidebarScroll.drawsBackground = NO;
  _sidebarScroll.hasVerticalScroller = YES;
  _sidebarScroll.autohidesScrollers = YES;
  _sidebarScroll.borderType = NSNoBorder;
  _sidebarDoc = [[LightSettingsFlippedView alloc] initWithFrame:NSZeroRect];
  _sidebarScroll.documentView = _sidebarDoc;
  [_sidebarHost addSubview:_sidebarScroll];

  __weak __typeof(self) weakSelf = self;
  for (NSUInteger i = 0; i < _categories.count; ++i) {
    NSDictionary* cat = _categories[i];
    LightSettingsSidebarRowView* row = [[LightSettingsSidebarRowView alloc]
        initWithTitle:cat[@"title"]
               symbol:cat[@"symbol"]
                color:cat[@"color"]
                index:static_cast<NSInteger>(i)];
    row.onSelect = ^(NSInteger idx) {
      [weakSelf selectCategory:idx];
    };
    [_sidebarDoc addSubview:row];
    [_sidebarRows addObject:row];
  }

  // Right detail pane (flush against sidebar with no vertical divider line).
  _detailPane = [[NSView alloc]
      initWithFrame:NSMakeRect(kSettingsSidebarWidth, 0,
                               780 - kSettingsSidebarWidth, 580)];
  _detailPane.wantsLayer = YES;
  _detailPane.layer.backgroundColor = NSColor.windowBackgroundColor.CGColor;
  _detailPane.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  [root addSubview:_detailPane];

  _detailScroll = [[NSScrollView alloc] initWithFrame:NSZeroRect];
  _detailScroll.drawsBackground = NO;
  _detailScroll.hasVerticalScroller = YES;
  _detailScroll.autohidesScrollers = YES;
  _detailScroll.borderType = NSNoBorder;
  _detailDoc = [[LightSettingsFlippedView alloc] initWithFrame:NSZeroRect];
  _detailScroll.documentView = _detailDoc;
  _detailScroll.contentView.postsBoundsChangedNotifications = YES;
  [NSNotificationCenter.defaultCenter
      addObserver:self
         selector:@selector(detailScrollBoundsDidChange:)
             name:NSViewBoundsDidChangeNotification
           object:_detailScroll.contentView];
  [_detailPane addSubview:_detailScroll];

  [self layoutWindowSubviews];
}

- (void)windowWillClose:(NSNotification*)notification {
  [_glassColorPicker dismiss];
  [self setSidebarPreviewHovering:NO];
}

- (void)setSidebarPreviewHovering:(BOOL)hovering {
  if (_sidebarPreviewHovering == hovering) {
    return;
  }
  _sidebarPreviewHovering = hovering;
  [NSNotificationCenter.defaultCenter
      postNotificationName:@"LightSettingsSidebarPreviewHoverNotification"
                    object:nil
                  userInfo:@{@"hovering" : @(hovering)}];
  if (hovering) {
    if (!_sidebarPreviewWatchTimer) {
      __weak __typeof(self) weakSelf = self;
      _sidebarPreviewWatchTimer = [NSTimer
          scheduledTimerWithTimeInterval:0.05
                                 repeats:YES
                                   block:^(NSTimer* t) {
                                     [weakSelf checkSidebarPreviewHoverState];
                                   }];
    }
  } else {
    [_sidebarPreviewWatchTimer invalidate];
    _sidebarPreviewWatchTimer = nil;
  }
}

- (void)checkSidebarPreviewHoverState {
  if (!_window.isVisible || !_sidebarPreviewCard ||
      !_sidebarPreviewCard.window) {
    [self setSidebarPreviewHovering:NO];
    return;
  }
  // Keep preview open while actively dragging a slider inside the card or
  // picking a tint color in NSColorPanel.
  if ([NSEvent pressedMouseButtons] != 0) {
    return;
  }
  NSPoint scrPt = [NSEvent mouseLocation];
  if (_glassColorPicker && _glassColorPicker.isVisible &&
      NSPointInRect(scrPt,
                    NSInsetRect(_glassColorPicker.panel.frame, -16, -16))) {
    return;
  }
  if (NSColorPanel.sharedColorPanelExists &&
      NSColorPanel.sharedColorPanel.isVisible &&
      NSPointInRect(scrPt,
                    NSInsetRect(NSColorPanel.sharedColorPanel.frame, -12, -12))) {
    return;
  }
  NSPoint winPt = [_window convertPointFromScreen:scrPt];
  NSPoint scrollPt = [_detailScroll convertPoint:winPt fromView:nil];
  if (!NSPointInRect(scrollPt, _detailScroll.bounds)) {
    [self setSidebarPreviewHovering:NO];
    return;
  }
  NSPoint cardPt = [_sidebarPreviewCard convertPoint:winPt fromView:nil];
  NSRect expandedBounds = NSInsetRect(_sidebarPreviewCard.bounds, -6.0, -26.0);
  if (!NSPointInRect(cardPt, expandedBounds)) {
    [self setSidebarPreviewHovering:NO];
  }
}

- (void)windowDidResize:(NSNotification*)notification {
  [self layoutWindowSubviews];
  [self rebuildDetailPage];
}

- (void)layoutWindowSubviews {
  NSRect sh = _sidebarHost.bounds;
  _searchField.frame =
      NSMakeRect(12.0, sh.size.height - 76.0, sh.size.width - 24.0, 28.0);
  _sidebarScroll.frame =
      NSMakeRect(0.0, 0.0, sh.size.width, std::max<CGFloat>(0.0, sh.size.height - 86.0));
  [self layoutSidebarRows];

  NSRect dp = _detailPane.bounds;
  _detailScroll.frame = NSMakeRect(0.0, 0.0, dp.size.width, dp.size.height);
}

- (void)layoutSidebarRows {
  NSString* query =
      [_searchField.stringValue stringByTrimmingCharactersInSet:
                                    NSCharacterSet.whitespaceCharacterSet]
          .lowercaseString;
  CGFloat w = _sidebarScroll.bounds.size.width;
  CGFloat y = 4.0;
  for (NSUInteger i = 0; i < _sidebarRows.count; ++i) {
    LightSettingsSidebarRowView* row = _sidebarRows[i];
    NSDictionary* cat = _categories[i];
    BOOL match = query.length == 0 ||
                 [[cat[@"title"] lowercaseString] containsString:query] ||
                 [[cat[@"keywords"] lowercaseString] containsString:query];
    row.hidden = !match;
    if (match) {
      row.frame = NSMakeRect(10.0, y, std::max<CGFloat>(0.0, w - 20.0), 32.0);
      y += 34.0;
    }
  }
  _sidebarDoc.frame =
      NSMakeRect(0.0, 0.0, w, std::max<CGFloat>(_sidebarScroll.bounds.size.height, y + 8.0));
}

- (void)controlTextDidChange:(NSNotification*)obj {
  if (obj.object == _searchField) {
    [self layoutSidebarRows];
  }
}

- (void)selectCategoryByTitle:(NSString*)title {
  for (NSUInteger i = 0; i < _categories.count; ++i) {
    if ([_categories[i][@"title"] isEqualToString:title]) {
      [self selectCategory:static_cast<NSInteger>(i)];
      return;
    }
  }
}

- (void)updateSidebarSelectionHighlight:(NSInteger)index {
  _selectedCategory = index;
  for (NSUInteger i = 0; i < _sidebarRows.count; ++i) {
    _sidebarRows[i].selected = (static_cast<NSInteger>(i) == index);
  }
}

- (void)detailScrollBoundsDidChange:(NSNotification*)note {
  if (_programmaticScrolling || _categorySectionYs.count == 0) {
    return;
  }
  CGFloat visY = _detailScroll.contentView.bounds.origin.y + 44.0;
  NSInteger best = 0;
  for (NSUInteger i = 0; i < _categorySectionYs.count; ++i) {
    if (_categorySectionYs[i].doubleValue <= visY) {
      best = static_cast<NSInteger>(i);
    } else {
      break;
    }
  }
  if (best != _selectedCategory) {
    [self updateSidebarSelectionHighlight:best];
  }
}

- (void)selectCategory:(NSInteger)index {
  if (index < 0 || index >= static_cast<NSInteger>(_categories.count)) {
    return;
  }
  [self updateSidebarSelectionHighlight:index];
  if (index < static_cast<NSInteger>(_categorySectionYs.count) && _detailScroll) {
    CGFloat maxScrollY = std::max<CGFloat>(
        0.0,
        _detailDoc.frame.size.height - _detailScroll.contentView.bounds.size.height);
    CGFloat targetY = std::clamp<CGFloat>(
        _categorySectionYs[index].doubleValue - 16.0, 0.0, maxScrollY);
    _programmaticScrolling = YES;
    NSRect targetBounds = _detailScroll.contentView.bounds;
    targetBounds.origin.y = targetY;
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext* ctx) {
      ctx.duration = 0.24;
      ctx.timingFunction =
          [CAMediaTimingFunction functionWithControlPoints:0.16 :1.0 :0.30 :1.0];
      _detailScroll.contentView.animator.bounds = targetBounds;
    }
                        completionHandler:^{
                          self->_programmaticScrolling = NO;
                          [self->_detailScroll reflectScrolledClipView:
                                                   self->_detailScroll.contentView];
                        }];
  }
}

// -----------------------------------------------------------------------------
// Card & Row Builders (System Settings Form Style)
// -----------------------------------------------------------------------------
- (NSView*)makeRowWithTitle:(NSString*)title
                   subtitle:(NSString*)subtitle
                    control:(NSView*)control
                      width:(CGFloat)width {
  CGFloat rowH = subtitle.length > 0 ? 54.0 : 40.0;
  LightSettingsFlippedView* row = [[LightSettingsFlippedView alloc]
      initWithFrame:NSMakeRect(0, 0, width, rowH)];

  CGFloat controlW = control ? control.frame.size.width : 0.0;
  CGFloat controlH = control ? control.frame.size.height : 0.0;
  CGFloat textMaxW = std::max<CGFloat>(120.0, width - controlW - 44.0);

  NSTextField* titleLbl = [NSTextField labelWithString:title];
  titleLbl.font = [NSFont systemFontOfSize:13.0 weight:NSFontWeightRegular];
  titleLbl.textColor = NSColor.labelColor;
  titleLbl.lineBreakMode = NSLineBreakByTruncatingTail;
  NSSize tFit = [titleLbl sizeThatFits:NSMakeSize(textMaxW, 24.0)];

  if (subtitle.length > 0) {
    titleLbl.frame = NSMakeRect(14.0, 9.0, textMaxW, std::ceil(tFit.height));
    NSTextField* subLbl = [NSTextField labelWithString:subtitle];
    subLbl.font = [NSFont systemFontOfSize:11.0 weight:NSFontWeightRegular];
    subLbl.textColor = NSColor.secondaryLabelColor;
    subLbl.lineBreakMode = NSLineBreakByTruncatingTail;
    NSSize sFit = [subLbl sizeThatFits:NSMakeSize(textMaxW, 20.0)];
    subLbl.frame = NSMakeRect(14.0, 28.0, textMaxW, std::ceil(sFit.height));
    [row addSubview:subLbl];
  } else {
    titleLbl.frame =
        NSMakeRect(14.0, std::floor((rowH - tFit.height) * 0.5), textMaxW,
                   std::ceil(tFit.height));
  }
  [row addSubview:titleLbl];

  if (control) {
    control.frame = NSMakeRect(width - controlW - 14.0,
                               std::floor((rowH - controlH) * 0.5), controlW,
                               controlH);
    [row addSubview:control];
  }
  return row;
}

- (NSView*)makeSwitchRow:(NSString*)title
                subtitle:(NSString*)subtitle
                   value:(BOOL)value
                   width:(CGFloat)width
                onChange:(void (^)(BOOL newValue))onChange {
  NSSwitch* sw = [[NSSwitch alloc] initWithFrame:NSMakeRect(0, 0, 38, 22)];
  sw.state = value ? NSControlStateValueOn : NSControlStateValueOff;
  LightControlBlockTarget* tgt =
      [LightControlBlockTarget targetWithBlock:^(id sender) {
        NSSwitch* s = (NSSwitch*)sender;
        if (onChange) {
          onChange(s.state == NSControlStateValueOn);
        }
      }];
  [_retainedTargets addObject:tgt];
  sw.target = tgt;
  sw.action = @selector(invoke:);
  [sw sizeToFit];
  return [self makeRowWithTitle:title
                       subtitle:subtitle
                        control:sw
                          width:width];
}

- (NSView*)makePopupRow:(NSString*)title
               subtitle:(NSString*)subtitle
                  items:(NSArray<NSString*>*)items
          selectedIndex:(NSInteger)selectedIndex
                  width:(CGFloat)width
               onChange:(void (^)(NSInteger idx))onChange {
  NSPopUpButton* pop =
      [[NSPopUpButton alloc] initWithFrame:NSMakeRect(0, 0, 190, 26)
                                 pullsDown:NO];
  pop.font = [NSFont systemFontOfSize:12.5];
  [pop addItemsWithTitles:items];
  if (selectedIndex >= 0 &&
      selectedIndex < static_cast<NSInteger>(items.count)) {
    [pop selectItemAtIndex:selectedIndex];
  }
  LightControlBlockTarget* tgt =
      [LightControlBlockTarget targetWithBlock:^(id sender) {
        NSPopUpButton* p = (NSPopUpButton*)sender;
        if (onChange) {
          onChange(p.indexOfSelectedItem);
        }
      }];
  [_retainedTargets addObject:tgt];
  pop.target = tgt;
  pop.action = @selector(invoke:);
  return [self makeRowWithTitle:title
                       subtitle:subtitle
                        control:pop
                          width:width];
}

- (NSView*)makeSliderRow:(NSString*)title
                subtitle:(NSString*)subtitle
                   value:(double)value
                     min:(double)minVal
                     max:(double)maxVal
                  suffix:(NSString*)suffix
              isFloating:(BOOL)isFloating
                   width:(CGFloat)width
                onChange:(void (^)(double val))onChange {
  NSView* wrap = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 196, 24)];
  NSTextField* valLbl = [NSTextField
      labelWithString:(isFloating
                           ? [NSString stringWithFormat:@"%.1f%@", value, suffix]
                           : [NSString stringWithFormat:@"%.0f%@", value, suffix])];
  valLbl.font = [NSFont monospacedDigitSystemFontOfSize:12.0
                                                 weight:NSFontWeightRegular];
  valLbl.textColor = NSColor.secondaryLabelColor;
  valLbl.alignment = NSTextAlignmentRight;
  valLbl.frame = NSMakeRect(142, 4, 54, 16);
  [wrap addSubview:valLbl];

  NSSlider* slider = [NSSlider sliderWithValue:value
                                      minValue:minVal
                                      maxValue:maxVal
                                        target:nil
                                        action:nil];
  slider.continuous = YES;
  slider.frame = NSMakeRect(0, 2, 138, 20);
  LightControlBlockTarget* tgt =
      [LightControlBlockTarget targetWithBlock:^(id sender) {
        NSSlider* s = (NSSlider*)sender;
        double v = isFloating ? (std::round(s.doubleValue * 10.0) / 10.0)
                              : std::round(s.doubleValue);
        valLbl.stringValue =
            isFloating ? [NSString stringWithFormat:@"%.1f%@", v, suffix]
                       : [NSString stringWithFormat:@"%.0f%@", v, suffix];
        if (onChange) {
          onChange(v);
        }
      }];
  [_retainedTargets addObject:tgt];
  slider.target = tgt;
  slider.action = @selector(invoke:);
  [wrap addSubview:slider];

  return [self makeRowWithTitle:title
                       subtitle:subtitle
                        control:wrap
                          width:width];
}

- (NSView*)makeButtonRow:(NSString*)title
                subtitle:(NSString*)subtitle
             buttonTitle:(NSString*)buttonTitle
                   width:(CGFloat)width
                onAction:(void (^)(void))onAction {
  NSButton* btn = [NSButton buttonWithTitle:buttonTitle
                                     target:nil
                                     action:nil];
  btn.bezelStyle = NSBezelStylePush;
  btn.font = [NSFont systemFontOfSize:12.5];
  LightControlBlockTarget* tgt =
      [LightControlBlockTarget targetWithBlock:^(id sender) {
        if (onAction) {
          onAction();
        }
      }];
  [_retainedTargets addObject:tgt];
  btn.target = tgt;
  btn.action = @selector(invoke:);
  [btn sizeToFit];
  NSRect bf = btn.frame;
  btn.frame = NSMakeRect(0, 0, std::max<CGFloat>(90.0, bf.size.width + 12.0),
                         bf.size.height);
  return [self makeRowWithTitle:title
                       subtitle:subtitle
                        control:btn
                          width:width];
}

- (NSView*)makeGlassTintColorRow:(CGFloat)width {
  NSView* wrap = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 250, 26)];

  double r = UDGetDouble(@"LightSidebarTintR", 1.0);
  double g = UDGetDouble(@"LightSidebarTintG", 1.0);
  double b = UDGetDouble(@"LightSidebarTintB", 1.0);
  double alphaPct =
      std::clamp<double>(UDGetDouble(@"LightSidebarTintAlpha", 4.0), 0.0, 100.0);

  NSTextField* opacityLbl = [NSTextField
      labelWithString:[NSString stringWithFormat:@"%.0f%%", alphaPct]];
  opacityLbl.font = [NSFont monospacedDigitSystemFontOfSize:11.5
                                                     weight:NSFontWeightRegular];
  opacityLbl.textColor = NSColor.secondaryLabelColor;
  opacityLbl.alignment = NSTextAlignmentRight;
  opacityLbl.frame = NSMakeRect(212, 5, 38, 16);
  [wrap addSubview:opacityLbl];

  LightColorSwatchPillView* swatchPill =
      [[LightColorSwatchPillView alloc] initWithFrame:NSMakeRect(166, 1, 42, 24)];
  swatchPill.color =
      [NSColor colorWithSRGBRed:r green:g blue:b alpha:(alphaPct / 100.0)];
  swatchPill.toolTip = @"Open Liquid Glass Color & Opacity Picker";

  __weak __typeof(self) weakSelf = self;
  __weak LightColorSwatchPillView* weakPill = swatchPill;
  __weak NSTextField* weakOpacityLbl = opacityLbl;
  swatchPill.onClick = ^(LightColorSwatchPillView* sender) {
    __strong __typeof(weakSelf) s = weakSelf;
    if (!s) return;
    if (!s->_glassColorPicker) {
      s->_glassColorPicker = [[LightGlassColorPickerPopover alloc] init];
    }
    if (s->_glassColorPicker.isVisible) {
      [s->_glassColorPicker dismiss];
      return;
    }
    s->_glassColorPicker.onColorChanged =
        ^(CGFloat cr, CGFloat cg, CGFloat cb, CGFloat ca) {
          double pct = std::round(std::clamp<double>(ca, 0.0, 1.0) * 100.0);
          [NSUserDefaults.standardUserDefaults setDouble:cr
                                                  forKey:@"LightSidebarTintR"];
          [NSUserDefaults.standardUserDefaults setDouble:cg
                                                  forKey:@"LightSidebarTintG"];
          [NSUserDefaults.standardUserDefaults setDouble:cb
                                                  forKey:@"LightSidebarTintB"];
          [NSUserDefaults.standardUserDefaults setDouble:pct
                                                  forKey:@"LightSidebarTintAlpha"];
          weakPill.color =
              [NSColor colorWithSRGBRed:cr green:cg blue:cb alpha:(pct / 100.0)];
          weakOpacityLbl.stringValue = [NSString stringWithFormat:@"%.0f%%", pct];
          PostLightSettingsChanged();
        };
    double curR = UDGetDouble(@"LightSidebarTintR", 1.0);
    double curG = UDGetDouble(@"LightSidebarTintG", 1.0);
    double curB = UDGetDouble(@"LightSidebarTintB", 1.0);
    double curA = std::clamp<double>(
                      UDGetDouble(@"LightSidebarTintAlpha", 4.0), 0.0, 100.0) /
                  100.0;
    [s setSidebarPreviewHovering:YES];
    [s->_glassColorPicker showRelativeToView:sender
                                           r:curR
                                           g:curG
                                           b:curB
                                       alpha:curA];
  };
  [wrap addSubview:swatchPill];

  struct SwatchSpec {
    CGFloat r, g, b;
    NSString* tip;
  };
  const SwatchSpec kSwatches[] = {
      {1.00, 1.00, 1.00, @"Ice White"},
      {0.07, 0.08, 0.10, @"Obsidian"},
      {0.75, 0.48, 0.60, @"Plum"},
      {0.30, 0.55, 0.96, @"Ocean Blue"},
      {0.61, 0.42, 0.94, @"Violet"},
      {0.25, 0.69, 0.42, @"Emerald"},
      {0.93, 0.52, 0.20, @"Amber"},
  };
  for (size_t i = 0; i < std::size(kSwatches); ++i) {
    CGFloat sx = static_cast<CGFloat>(i) * 23.0;
    NSButton* swBtn = [[NSButton alloc] initWithFrame:NSMakeRect(sx, 4, 18, 18)];
    swBtn.bordered = NO;
    swBtn.title = @"";
    swBtn.toolTip = kSwatches[i].tip;
    swBtn.wantsLayer = YES;
    swBtn.layer.cornerRadius = 9.0;
    swBtn.layer.backgroundColor =
        [NSColor colorWithSRGBRed:kSwatches[i].r
                            green:kSwatches[i].g
                             blue:kSwatches[i].b
                            alpha:1.0]
            .CGColor;
    swBtn.layer.borderWidth = 1.0;
    swBtn.layer.borderColor =
        [NSColor.labelColor colorWithAlphaComponent:0.25].CGColor;
    const CGFloat sr = kSwatches[i].r;
    const CGFloat sg = kSwatches[i].g;
    const CGFloat sb = kSwatches[i].b;
    LightControlBlockTarget* swTgt =
        [LightControlBlockTarget targetWithBlock:^(id sender) {
          [NSUserDefaults.standardUserDefaults setDouble:sr
                                                  forKey:@"LightSidebarTintR"];
          [NSUserDefaults.standardUserDefaults setDouble:sg
                                                  forKey:@"LightSidebarTintG"];
          [NSUserDefaults.standardUserDefaults setDouble:sb
                                                  forKey:@"LightSidebarTintB"];
          double curAlpha = UDGetDouble(@"LightSidebarTintAlpha", 4.0);
          if (curAlpha < 4.0 && !(sr > 0.99 && sg > 0.99 && sb > 0.99)) {
            curAlpha = 18.0;
            [NSUserDefaults.standardUserDefaults setDouble:curAlpha
                                                    forKey:@"LightSidebarTintAlpha"];
          }
          weakPill.color = [NSColor colorWithSRGBRed:sr
                                               green:sg
                                                blue:sb
                                               alpha:(curAlpha / 100.0)];
          weakOpacityLbl.stringValue = [NSString stringWithFormat:@"%.0f%%", curAlpha];
          __strong __typeof(weakSelf) s = weakSelf;
          if (s && s->_glassColorPicker && s->_glassColorPicker.isVisible) {
            [s->_glassColorPicker updateColorR:sr
                                             g:sg
                                             b:sb
                                         alpha:(curAlpha / 100.0)];
          }
          PostLightSettingsChanged();
        }];
    [_retainedTargets addObject:swTgt];
    swBtn.target = swTgt;
    swBtn.action = @selector(invoke:);
    [wrap addSubview:swBtn];
  }

  return [self makeRowWithTitle:@"Glass Tint & Opacity"
                       subtitle:@"Click the color swatch to pick any color and adjust opacity"
                        control:wrap
                          width:width];
}

- (CGFloat)appendSectionHeader:(NSString*)header
                          rows:(NSArray<NSView*>*)rows
                        atYPos:(CGFloat)y
                         width:(CGFloat)cardWidth
                         leftX:(CGFloat)leftX {
  if (header.length > 0) {
    NSTextField* hdr = [NSTextField labelWithString:header];
    hdr.font = [NSFont systemFontOfSize:12.0 weight:NSFontWeightSemibold];
    hdr.textColor = NSColor.secondaryLabelColor;
    hdr.frame = NSMakeRect(leftX + 4.0, y, cardWidth, 16.0);
    [_detailDoc addSubview:hdr];
    y += 22.0;
  }

  LightSettingsCardView* card =
      [[LightSettingsCardView alloc] initWithFrame:NSZeroRect];
  if ([header isEqualToString:@"Liquid Glass Sidebar"]) {
    _sidebarPreviewCard = card;
    __weak __typeof(self) weakSelf = self;
    card.onHoverChanged = ^(BOOL hovered) {
      if (hovered) {
        [weakSelf setSidebarPreviewHovering:YES];
      } else {
        [weakSelf checkSidebarPreviewHoverState];
      }
    };
  }
  CGFloat cy = 0.0;
  for (NSUInteger i = 0; i < rows.count; ++i) {
    NSView* r = rows[i];
    NSRect rf = r.frame;
    r.frame = NSMakeRect(0.0, cy, cardWidth, rf.size.height);
    [card addSubview:r];
    cy += rf.size.height;
    if (i + 1 < rows.count) {
      NSBox* sep = [[NSBox alloc]
          initWithFrame:NSMakeRect(14.0, cy, cardWidth - 28.0, 0.5)];
      sep.boxType = NSBoxCustom;
      sep.borderWidth = 0.0;
      sep.fillColor = [NSColor.separatorColor colorWithAlphaComponent:0.38];
      [card addSubview:sep];
      cy += 1.0;
    }
  }
  card.frame = NSMakeRect(leftX, y, cardWidth, cy);
  [_detailDoc addSubview:card];
  return y + cy + 20.0;
}

- (CGFloat)appendCategoryTitleForIndex:(NSInteger)catIdx
                                atYPos:(CGFloat)y
                                 width:(CGFloat)cardWidth
                                 leftX:(CGFloat)leftX {
  if (catIdx > 0) {
    NSBox* sep = [[NSBox alloc]
        initWithFrame:NSMakeRect(leftX, y, cardWidth, 0.5)];
    sep.boxType = NSBoxCustom;
    sep.borderWidth = 0.0;
    sep.fillColor = [NSColor.separatorColor colorWithAlphaComponent:0.35];
    [_detailDoc addSubview:sep];
    y += 18.0;
  }
  [_categorySectionYs addObject:@(y)];
  NSDictionary* cat = _categories[catIdx];
  LightSettingsIconBadgeView* badge = [[LightSettingsIconBadgeView alloc]
      initWithSymbol:cat[@"symbol"]
               color:cat[@"color"]];
  badge.frame = NSMakeRect(leftX, y + 2.0, 24.0, 24.0);
  [_detailDoc addSubview:badge];

  NSTextField* titleLbl = [NSTextField labelWithString:cat[@"title"]];
  titleLbl.font = [NSFont systemFontOfSize:19.0 weight:NSFontWeightBold];
  titleLbl.textColor = NSColor.labelColor;
  titleLbl.frame = NSMakeRect(leftX + 34.0, y, cardWidth - 34.0, 26.0);
  [_detailDoc addSubview:titleLbl];
  return y + 36.0;
}

// -----------------------------------------------------------------------------
// Page Rebuilder (Single continuous scroller across all categories)
// -----------------------------------------------------------------------------
- (void)rebuildDetailPage {
  CGFloat savedScrollY =
      _detailScroll ? _detailScroll.contentView.bounds.origin.y : 0.0;
  [_retainedTargets removeAllObjects];
  [_categorySectionYs removeAllObjects];
  for (NSView* sub in [_detailDoc.subviews copy]) {
    [sub removeFromSuperview];
  }

  CGFloat availW = _detailScroll.bounds.size.width;
  CGFloat cardW = std::min<CGFloat>(kContentMaxWidth,
                                    std::max<CGFloat>(340.0, availW - 56.0));
  CGFloat leftX = 28.0;
  CGFloat y = 26.0;

  PrefService* prefs = _profile ? _profile->GetPrefs() : nullptr;
  PrefService* localState =
      g_browser_process ? g_browser_process->local_state() : nullptr;
  __weak __typeof(self) weakSelf = self;

  for (NSInteger catIdx = 0;
       catIdx < static_cast<NSInteger>(_categories.count); ++catIdx) {
    y = [self appendCategoryTitleForIndex:catIdx
                                   atYPos:y
                                    width:cardW
                                    leftX:leftX];
    switch (catIdx) {
      case 0: {  // Custom
      NSArray* cornerRows = @[
        [self makeSwitchRow:@"Dynamic Per-Corner Square on Screen Edges"
                   subtitle:@"Set individual corners (TL, TR, BL, BR) to 0 when touching screen edges"
                      value:UDGetBool(@"LightAutoCornerRadiusEnabled", true)
                      width:cardW
                   onChange:^(BOOL v) {
                     UDSetBool(@"LightAutoCornerRadiusEnabled", v);
                   }],
        [self makeSliderRow:@"Base Window Corner Radius"
                   subtitle:@"Corner radius used when not touching screen edges"
                      value:UDGetDouble(@"LightBaseWindowCornerRadius", 20.0)
                        min:0.0
                        max:32.0
                     suffix:@" pt"
                 isFloating:NO
                      width:cardW
                   onChange:^(double v) {
                     UDSetDouble(@"LightBaseWindowCornerRadius", v);
                   }],
        [self makeSwitchRow:@"Auto-Square Top-Left Corner"
                   subtitle:nil
                      value:UDGetBool(@"LightAutoCornerTopLeft", true)
                      width:cardW
                   onChange:^(BOOL v) {
                     UDSetBool(@"LightAutoCornerTopLeft", v);
                   }],
        [self makeSwitchRow:@"Auto-Square Top-Right Corner"
                   subtitle:nil
                      value:UDGetBool(@"LightAutoCornerTopRight", true)
                      width:cardW
                   onChange:^(BOOL v) {
                     UDSetBool(@"LightAutoCornerTopRight", v);
                   }],
        [self makeSwitchRow:@"Auto-Square Bottom-Left Corner"
                   subtitle:nil
                      value:UDGetBool(@"LightAutoCornerBottomLeft", true)
                      width:cardW
                   onChange:^(BOOL v) {
                     UDSetBool(@"LightAutoCornerBottomLeft", v);
                   }],
        [self makeSwitchRow:@"Auto-Square Bottom-Right Corner"
                   subtitle:nil
                      value:UDGetBool(@"LightAutoCornerBottomRight", true)
                      width:cardW
                   onChange:^(BOOL v) {
                     UDSetBool(@"LightAutoCornerBottomRight", v);
                   }],
      ];
      y = [self appendSectionHeader:@"Window Corners"
                               rows:cornerRows
                             atYPos:y
                              width:cardW
                              leftX:leftX];

      // Map Adaptive Scrim: 2 = Adaptive (Default), 0 = Automatic, 1 = Off (Pure Raw Glass)
      NSInteger adaptiveRaw = UDGetInt(@"LightSidebarGlassAdaptive", 2);
      NSInteger adaptiveMenuIdx =
          (adaptiveRaw == 1) ? 2 : ((adaptiveRaw == 0) ? 1 : 0);

      BOOL followSystemGlass =
          UDGetBool(@"LightSidebarGlassFollowSystem", true);
      NSMutableArray* sidebarRows = [NSMutableArray array];
      [sidebarRows addObject:
        [self makeSwitchRow:@"Follow System"
                   subtitle:@"Use macOS system default glass clearance"
                      value:followSystemGlass
                      width:cardW
                   onChange:^(BOOL v) {
                     [NSUserDefaults.standardUserDefaults
                         setBool:v
                          forKey:@"LightSidebarGlassFollowSystem"];
                     SyncGlassClearanceDefaults();
                     PostLightSettingsChanged();
                     [weakSelf rebuildDetailPage];
                   }]];
      if (!followSystemGlass) {
        double clearanceVal = std::clamp(
            UDGetDouble(@"LightSidebarGlassClearance",
                        DefaultGlassClearancePct()),
            0.0, 100.0);
        [sidebarRows addObject:
          [self makeSliderRow:@"Glass Material Style"
                     subtitle:@"Blend from pure raw Clear glass (0%) to Blurred glass (100%)"
                        value:clearanceVal
                          min:0.0
                          max:100.0
                       suffix:@"%"
                   isFloating:NO
                        width:cardW
                     onChange:^(double v) {
                       [NSUserDefaults.standardUserDefaults
                           setDouble:v
                              forKey:@"LightSidebarGlassClearance"];
                       SyncGlassClearanceDefaults();
                       PostLightSettingsChanged();
                     }]];
      }
      [sidebarRows addObjectsFromArray:@[
        [self makePopupRow:@"Adaptive Readability Scrim"
                  subtitle:@"Turn Off for raw un-dimmed refractive glass over bright/dark pages"
                     items:@[
                       @"Adaptive (Default)", @"Automatic",
                       @"Off (Pure Raw Glass)"
                     ]
             selectedIndex:adaptiveMenuIdx
                     width:cardW
                  onChange:^(NSInteger idx) {
                    NSInteger mapped = (idx == 2) ? 1 : ((idx == 1) ? 0 : 2);
                    UDSetInt(@"LightSidebarGlassAdaptive", mapped);
                  }],
        [self makeSwitchRow:@"Interactive Glass Specular Lensing"
                   subtitle:@"Dynamic macOS Liquid Glass lensing response on interaction"
                      value:UDGetBool(@"LightSidebarGlassInteractive", true)
                      width:cardW
                   onChange:^(BOOL v) {
                     UDSetBool(@"LightSidebarGlassInteractive", v);
                   }],
        [self makeGlassTintColorRow:cardW],
        [self makeSwitchRow:@"Compact Mode"
                   subtitle:@"Auto-hide sidebar when not hovering the left edge"
                      value:UDGetBool(@"LightSidebarAutoHide", true)
                      width:cardW
                   onChange:^(BOOL v) {
                     UDSetBool(@"LightSidebarAutoHide", v);
                   }],
        [self makeSliderRow:@"Sidebar Corner Radius"
                   subtitle:nil
                      value:UDGetDouble(@"LightSidebarCornerRadius", 20.0)
                        min:8.0
                        max:30.0
                     suffix:@" pt"
                 isFloating:NO
                      width:cardW
                   onChange:^(double v) {
                     UDSetDouble(@"LightSidebarCornerRadius", v);
                   }],
        [self makeSliderRow:@"Animation Speed"
                   subtitle:@"Spring animation speed when revealing and hiding the sidebar"
                      value:UDGetDouble(
                                @"LightSidebarAnimSpeed",
                                UDGetDouble(@"LightSidebarOpenSpeed", 4.0))
                        min:1.0
                        max:8.0
                     suffix:@"×"
                 isFloating:YES
                      width:cardW
                   onChange:^(double v) {
                     UDSetDouble(@"LightSidebarAnimSpeed", v);
                   }],
        [self makeSliderRow:@"Motion Blur Radius"
                   subtitle:@"Gaussian blur applied to sidebar contents while springing"
                      value:UDGetDouble(@"LightSidebarBlurRadius", 14.0)
                        min:0.0
                        max:28.0
                     suffix:@" pt"
                 isFloating:NO
                      width:cardW
                   onChange:^(double v) {
                     UDSetDouble(@"LightSidebarBlurRadius", v);
                   }],
      ]];
      y = [self appendSectionHeader:@"Liquid Glass Sidebar"
                               rows:sidebarRows
                             atYPos:y
                              width:cardW
                              leftX:leftX];

      NSArray* diagRows = @[
        [self makeButtonRow:@"Reset Custom Preferences"
                   subtitle:@"Restore all Custom corner & sidebar settings to defaults"
                buttonTitle:@"Reset Defaults"
                      width:cardW
                   onAction:^{
                     NSArray<NSString*>* keys = @[
                       @"LightAutoCornerRadiusEnabled",
                       @"LightBaseWindowCornerRadius",
                       @"LightAutoCornerTopLeft",
                       @"LightAutoCornerTopRight",
                       @"LightAutoCornerBottomLeft",
                       @"LightAutoCornerBottomRight",
                       @"LightSidebarGlassFollowSystem",
                       @"LightSidebarGlassClearance",
                       @"LightSidebarGlassStyle",
                       @"LightSidebarGlassAdaptive",
                       @"LightSidebarGlassInteractive",
                       @"LightSidebarTintR",
                       @"LightSidebarTintG",
                       @"LightSidebarTintB",
                       @"LightSidebarTintAlpha",
                       @"LightSidebarShadowAlpha",
                       @"LightSidebarAutoHide",
                       @"LightSidebarWidth",
                       @"LightSidebarCornerRadius",
                       @"LightSidebarAnimSpeed",
                       @"LightSidebarOpenSpeed",
                       @"LightSidebarCloseSpeed",
                       @"LightSidebarBlurRadius",
                       @"LightSidebarTriggerWidth",
                       @"NSGlassTintAmount",
                       @"NSGlassDiffusionSetting",
                     ];
                     for (NSString* k in keys) {
                       [NSUserDefaults.standardUserDefaults removeObjectForKey:k];
                     }
                     SyncGlassClearanceDefaults();
                     PostLightSettingsChanged();
                     [weakSelf rebuildDetailPage];
                   }],
      ];
      y = [self appendSectionHeader:@"Diagnostics"
                               rows:diagRows
                             atYPos:y
                              width:cardW
                              leftX:leftX];
      break;
    }

    case 1: {  // Containers
      auto parseHex = [](const std::string& hex) -> NSColor* {
        unsigned int rgb = 0x0A84FF;
        if (!hex.empty() && hex[0] == '#' && hex.size() == 7) {
          std::sscanf(hex.c_str() + 1, "%x", &rgb);
        }
        return [NSColor colorWithSRGBRed:((rgb >> 16) & 0xFF) / 255.0
                                   green:((rgb >> 8) & 0xFF) / 255.0
                                    blue:(rgb & 0xFF) / 255.0
                                   alpha:1.0];
      };

      auto makeSwatch = [](NSColor* col) -> NSImage* {
        NSImage* img = [NSImage imageWithSize:NSMakeSize(12.0, 12.0)
                                      flipped:NO
                               drawingHandler:^BOOL(NSRect dst) {
                                 [col setFill];
                                 [[NSBezierPath
                                     bezierPathWithOvalInRect:NSInsetRect(dst, 1.0, 1.0)]
                                     fill];
                                 return YES;
                               }];
        [img setTemplate:NO];
        return img;
      };

      auto describeBehavior = [](const LightTabContainer& c) -> NSString* {
        switch (c.clear_behavior) {
          case LightContainerClearBehavior::kOnAllTabsClosed:
            return @"Clears when all tabs in container close (no history)";
          case LightContainerClearBehavior::kOnBrowserQuit:
            return @"Clears when Light quits (no history)";
          case LightContainerClearBehavior::kKeep:
          default:
            return @"Isolated persistent cookies & site data";
        }
      };

      NSArray* behaviorRows = @[
        [self makeSwitchRow:@"Open new tabs in active container"
                   subtitle:@"When enabled, clicking + or opening a new tab while viewing a contained tab inherits its container."
                      value:(LightNewTabInheritsActiveContainer() ? YES : NO)
                      width:cardW
                   onChange:^(BOOL on) {
                     LightSetNewTabInheritsActiveContainer(on ? true : false);
                   }],
      ];
      y = [self appendSectionHeader:@"Behavior"
                               rows:behaviorRows
                             atYPos:y
                              width:cardW
                              leftX:leftX];

      std::vector<LightTabContainer> containers = LightGetTabContainers();
      std::optional<LightTabContainer> editingContainer;
      if (_editingContainerId.length > 0) {
        std::string editCid = base::SysNSStringToUTF8(_editingContainerId);
        for (const auto& c : containers) {
          if (c.id == editCid) {
            editingContainer = c;
            break;
          }
        }
        if (!editingContainer) {
          _editingContainerId = nil;
        }
      }

      NSMutableArray* existingRows = [NSMutableArray array];
      for (const auto& c : containers) {
        std::string cid = c.id;
        NSString* nsCid = base::SysUTF8ToNSString(cid);
        NSView* row = [[LightSettingsFlippedView alloc]
            initWithFrame:NSMakeRect(0, 0, cardW, 52.0)];

        // Flat-colored SF Symbol preview (no colored background squircle).
        NSImageView* iconPreview =
            [[NSImageView alloc] initWithFrame:NSMakeRect(14.0, 14.0, 24.0, 24.0)];
        iconPreview.imageScaling = NSImageScaleProportionallyDown;
        iconPreview.image =
            SettingsSymbol(base::SysUTF8ToNSString(c.symbol), 16.0,
                           NSFontWeightSemibold);
        iconPreview.contentTintColor = parseHex(c.color_hex);
        [row addSubview:iconPreview];

        NSTextField* titleLbl =
            [NSTextField labelWithString:base::SysUTF8ToNSString(c.name)];
        titleLbl.font = [NSFont systemFontOfSize:13.0 weight:NSFontWeightMedium];
        titleLbl.textColor = NSColor.labelColor;
        titleLbl.frame = NSMakeRect(48.0, 9.0, std::max<CGFloat>(100.0, cardW - 266.0), 17.0);
        [row addSubview:titleLbl];

        NSTextField* subLbl = [NSTextField labelWithString:describeBehavior(c)];
        subLbl.font = [NSFont systemFontOfSize:11.0 weight:NSFontWeightRegular];
        subLbl.textColor = NSColor.secondaryLabelColor;
        subLbl.frame = NSMakeRect(48.0, 28.0, std::max<CGFloat>(100.0, cardW - 266.0), 15.0);
        [row addSubview:subLbl];

        NSButton* editBtn = [NSButton buttonWithTitle:@"Edit"
                                               target:nil
                                               action:nil];
        editBtn.bezelStyle = NSBezelStylePush;
        editBtn.font = [NSFont systemFontOfSize:12.0];
        editBtn.frame = NSMakeRect(cardW - 210.0, 12.0, 48.0, 26.0);
        LightControlBlockTarget* editTgt =
            [LightControlBlockTarget targetWithBlock:^(id sender) {
              __strong __typeof(weakSelf) s = weakSelf;
              if (s) {
                s->_editingContainerId = nsCid;
                [s rebuildDetailPage];
              }
            }];
        [_retainedTargets addObject:editTgt];
        editBtn.target = editTgt;
        editBtn.action = @selector(invoke:);
        [row addSubview:editBtn];

        NSButton* clearBtn = [NSButton buttonWithTitle:@"Clear Data"
                                                target:nil
                                                action:nil];
        clearBtn.bezelStyle = NSBezelStylePush;
        clearBtn.font = [NSFont systemFontOfSize:12.0];
        clearBtn.frame = NSMakeRect(cardW - 156.0, 12.0, 82.0, 26.0);
        LightControlBlockTarget* clearTgt =
            [LightControlBlockTarget targetWithBlock:^(id sender) {
              __strong __typeof(weakSelf) s = weakSelf;
              if (s && s->_profile) {
                LightClearTabContainerData(s->_profile, cid);
              }
            }];
        [_retainedTargets addObject:clearTgt];
        clearBtn.target = clearTgt;
        clearBtn.action = @selector(invoke:);
        [row addSubview:clearBtn];

        NSButton* delBtn = [NSButton buttonWithTitle:@"Delete"
                                              target:nil
                                              action:nil];
        delBtn.bezelStyle = NSBezelStylePush;
        delBtn.font = [NSFont systemFontOfSize:12.0];
        delBtn.frame = NSMakeRect(cardW - 68.0, 12.0, 56.0, 26.0);
        LightControlBlockTarget* delTgt =
            [LightControlBlockTarget targetWithBlock:^(id sender) {
              __strong __typeof(weakSelf) s = weakSelf;
              if (s && [s->_editingContainerId isEqualToString:nsCid]) {
                s->_editingContainerId = nil;
              }
              LightDeleteTabContainer(cid);
              [weakSelf rebuildDetailPage];
            }];
        [_retainedTargets addObject:delTgt];
        delBtn.target = delTgt;
        delBtn.action = @selector(invoke:);
        [row addSubview:delBtn];

        [existingRows addObject:row];
      }
      if (existingRows.count == 0) {
        [existingRows
            addObject:[self makeRowWithTitle:@"No Tab Containers"
                                    subtitle:@"Create a container below or reset defaults."
                                     control:nil
                                       width:cardW]];
      }
      y = [self appendSectionHeader:@"Tab Containers"
                               rows:existingRows
                             atYPos:y
                              width:cardW
                              leftX:leftX];

      // Create or Edit Container card.
      NSTextField* nameField =
          [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 210, 24)];
      nameField.placeholderString = @"e.g. Banking, Social, Work";
      nameField.font = [NSFont systemFontOfSize:12.5];
      if (editingContainer) {
        nameField.stringValue = base::SysUTF8ToNSString(editingContainer->name);
      }

      NSArray<NSString*>* symbolNames = @[
        @"eye.slash", @"person", @"briefcase", @"bag", @"shield", @"star",
        @"flame", @"globe", @"lock", @"heart"
      ];
      NSArray<NSString*>* symbolLabels = @[
        @"Private", @"Person", @"Briefcase", @"Shopping Bag", @"Shield",
        @"Star", @"Flame", @"Globe", @"Lock", @"Heart"
      ];
      NSPopUpButton* symbolPop =
          [[NSPopUpButton alloc] initWithFrame:NSMakeRect(0, 0, 210, 26)
                                     pullsDown:NO];
      symbolPop.font = [NSFont systemFontOfSize:12.5];
      NSInteger selectedSymIdx = 0;
      for (NSUInteger i = 0; i < symbolLabels.count; ++i) {
        [symbolPop addItemWithTitle:symbolLabels[i]];
        NSMenuItem* mi = symbolPop.lastItem;
        NSImage* symImg = SettingsSymbol(symbolNames[i], 13.0, NSFontWeightRegular);
        [symImg setTemplate:YES];
        mi.image = symImg;
        if (@available(macOS 27, *)) {
          mi.preferredImageVisibility = NSMenuItemImageVisibilityVisible;
        }
        if (editingContainer &&
            editingContainer->symbol == base::SysNSStringToUTF8(symbolNames[i])) {
          selectedSymIdx = static_cast<NSInteger>(i);
        }
      }
      [symbolPop selectItemAtIndex:selectedSymIdx];

      NSArray<NSString*>* colorLabels = @[
        @"Purple", @"Blue", @"Orange", @"Green", @"Red", @"Cyan", @"Pink",
        @"Gray"
      ];
      NSArray<NSString*>* colorHexes = @[
        @"#AF52DE", @"#0A84FF", @"#FF9F0A", @"#30D158", @"#FF453A", @"#64D2FF",
        @"#FF375F", @"#8E8E93"
      ];
      NSPopUpButton* colorPop =
          [[NSPopUpButton alloc] initWithFrame:NSMakeRect(0, 0, 210, 26)
                                     pullsDown:NO];
      colorPop.font = [NSFont systemFontOfSize:12.5];
      NSInteger selectedColIdx = 1;
      for (NSUInteger i = 0; i < colorLabels.count; ++i) {
        [colorPop addItemWithTitle:colorLabels[i]];
        NSMenuItem* mi = colorPop.lastItem;
        mi.image = makeSwatch(parseHex(base::SysNSStringToUTF8(colorHexes[i])));
        if (@available(macOS 27, *)) {
          mi.preferredImageVisibility = NSMenuItemImageVisibilityVisible;
        }
        if (editingContainer &&
            base::EqualsCaseInsensitiveASCII(
                editingContainer->color_hex,
                base::SysNSStringToUTF8(colorHexes[i]))) {
          selectedColIdx = static_cast<NSInteger>(i);
        }
      }
      [colorPop selectItemAtIndex:selectedColIdx];

      NSPopUpButton* behaviorPop =
          [[NSPopUpButton alloc] initWithFrame:NSMakeRect(0, 0, 210, 26)
                                     pullsDown:NO];
      behaviorPop.font = [NSFont systemFontOfSize:12.5];
      [behaviorPop addItemsWithTitles:@[
        @"Keep Data (Persistent)",
        @"Clear on Browser Quit",
        @"Clear When All Tabs Close"
      ]];
      NSInteger behaviorIdx =
          editingContainer ? static_cast<NSInteger>(editingContainer->clear_behavior)
                           : 0;
      [behaviorPop selectItemAtIndex:std::clamp<NSInteger>(behaviorIdx, 0, 2)];

      std::string capturedEditId = editingContainer ? editingContainer->id : "";
      NSMutableArray* editorRows = [NSMutableArray arrayWithArray:@[
        [self makeRowWithTitle:@"Container Name"
                      subtitle:@"Shown when right-clicking the + button in the sidebar"
                       control:nameField
                         width:cardW],
        [self makeRowWithTitle:@"Icon"
                      subtitle:nil
                       control:symbolPop
                         width:cardW],
        [self makeRowWithTitle:@"Accent Color"
                      subtitle:nil
                       control:colorPop
                         width:cardW],
        [self makeRowWithTitle:@"Data Lifetime"
                      subtitle:@"Choose when cookies, logins, and site data clear"
                       control:behaviorPop
                         width:cardW],
        [self makeButtonRow:(editingContainer ? @"Save Container" : @"Add Container")
                   subtitle:(editingContainer
                                 ? @"Update this container's name, icon, color, and data behavior"
                                 : @"Right-click the + button under your tabs to open a tab in any container")
                buttonTitle:(editingContainer ? @"Save Changes" : @"Add Container")
                      width:cardW
                   onAction:^{
                     NSString* rawName =
                         [nameField.stringValue
                             stringByTrimmingCharactersInSet:
                                 NSCharacterSet.whitespaceAndNewlineCharacterSet];
                     if (rawName.length == 0) {
                       return;
                     }
                     NSInteger symIdx = std::clamp<NSInteger>(
                         symbolPop.indexOfSelectedItem, 0,
                         static_cast<NSInteger>(symbolNames.count) - 1);
                     NSInteger colIdx = std::clamp<NSInteger>(
                         colorPop.indexOfSelectedItem, 0,
                         static_cast<NSInteger>(colorHexes.count) - 1);
                     NSInteger behIdx = std::clamp<NSInteger>(
                         behaviorPop.indexOfSelectedItem, 0, 2);
                     auto beh = static_cast<LightContainerClearBehavior>(behIdx);

                     LightTabContainer c;
                     if (!capturedEditId.empty()) {
                       c.id = capturedEditId;
                     } else {
                       NSString* slug =
                           [[rawName lowercaseString]
                               stringByReplacingOccurrencesOfString:@" "
                                                         withString:@"_"];
                       NSString* uniqueId = [NSString
                           stringWithFormat:@"%@_%ld", slug,
                                            (long)[NSDate.date timeIntervalSince1970]];
                       c.id = base::SysNSStringToUTF8(uniqueId);
                     }
                     c.name = base::SysNSStringToUTF8(rawName);
                     c.symbol = base::SysNSStringToUTF8(symbolNames[symIdx]);
                     c.color_hex = base::SysNSStringToUTF8(colorHexes[colIdx]);
                     c.clear_behavior = beh;
                     c.in_memory = (beh != LightContainerClearBehavior::kKeep);
                     LightAddTabContainer(c);
                     __strong __typeof(weakSelf) s = weakSelf;
                     if (s) {
                       s->_editingContainerId = nil;
                       [s rebuildDetailPage];
                     }
                   }],
      ]];
      if (editingContainer) {
        [editorRows addObject:[self makeButtonRow:@"Cancel Editing"
                                         subtitle:nil
                                      buttonTitle:@"Cancel"
                                            width:cardW
                                         onAction:^{
                                           __strong __typeof(weakSelf) s = weakSelf;
                                           if (s) {
                                             s->_editingContainerId = nil;
                                             [s rebuildDetailPage];
                                           }
                                         }]];
      }
      [editorRows addObject:[self makeButtonRow:@"Reset Defaults"
                                       subtitle:@"Restore Private, Personal, Work, and Shopping containers"
                                    buttonTitle:@"Reset Defaults"
                                          width:cardW
                                       onAction:^{
                                         __strong __typeof(weakSelf) s = weakSelf;
                                         if (s) {
                                           s->_editingContainerId = nil;
                                         }
                                         LightResetDefaultTabContainers();
                                         [weakSelf rebuildDetailPage];
                                       }]];

      y = [self appendSectionHeader:(editingContainer ? @"Edit Container"
                                                      : @"New Container")
                               rows:editorRows
                             atYPos:y
                              width:cardW
                              leftX:leftX];
      break;
    }

    case 2: {  // General
      int restoreVal = PrefGetInt(prefs, prefs::kRestoreOnStartup, 5);
      NSInteger startupIdx = (restoreVal == 1) ? 1 : 0;
      NSArray* startupRows = @[
        [self makePopupRow:@"On Startup"
                  subtitle:@"Choose what opens when you launch the browser"
                     items:@[
                       @"Open the New Tab Page",
                       @"Continue Where You Left Off"
                     ]
             selectedIndex:startupIdx
                     width:cardW
                  onChange:^(NSInteger idx) {
                    PrefSetInt(prefs, prefs::kRestoreOnStartup,
                               idx == 1 ? 1 : 5);
                  }],
        [self makeSwitchRow:@"Use Hardware Acceleration"
                   subtitle:@"Use GPU compositing and video decoding when available (restart required)"
                      value:PrefGetBool(localState,
                                        prefs::kHardwareAccelerationModeEnabled,
                                        true)
                      width:cardW
                   onChange:^(BOOL v) {
                     PrefSetBool(localState,
                                 prefs::kHardwareAccelerationModeEnabled, v);
                   }],
      ];
      y = [self appendSectionHeader:@"Startup & System"
                               rows:startupRows
                             atYPos:y
                              width:cardW
                              leftX:leftX];
      break;
    }

    case 3: {  // Appearance
      ThemeService* themeService =
          _profile ? ThemeServiceFactory::GetForProfile(_profile) : nullptr;
      NSInteger schemeIdx = 0;
      if (themeService) {
        auto s = themeService->GetBrowserColorScheme();
        if (s == ThemeService::BrowserColorScheme::kLight) {
          schemeIdx = 1;
        } else if (s == ThemeService::BrowserColorScheme::kDark) {
          schemeIdx = 2;
        }
      }
      NSArray* appRows = @[
        [self makePopupRow:@"Color Scheme"
                  subtitle:@"Choose Light, Dark, or match macOS appearance"
                     items:@[ @"System", @"Light", @"Dark" ]
             selectedIndex:schemeIdx
                     width:cardW
                  onChange:^(NSInteger idx) {
                    if (!themeService) {
                      return;
                    }
                    auto mode = ThemeService::BrowserColorScheme::kSystem;
                    if (idx == 1) {
                      mode = ThemeService::BrowserColorScheme::kLight;
                    } else if (idx == 2) {
                      mode = ThemeService::BrowserColorScheme::kDark;
                    }
                    themeService->SetBrowserColorScheme(mode);
                  }],
        [self makeSliderRow:@"Default Font Size"
                   subtitle:@"Standard web content font size"
                      value:PrefGetInt(prefs, prefs::kWebKitDefaultFontSize, 16)
                        min:10.0
                        max:24.0
                     suffix:@" px"
                 isFloating:NO
                      width:cardW
                   onChange:^(double v) {
                     PrefSetInt(prefs, prefs::kWebKitDefaultFontSize,
                                static_cast<int>(v));
                   }],
        [self makeSliderRow:@"Minimum Font Size"
                   subtitle:@"Smallest allowed font size on web pages"
                      value:PrefGetInt(prefs, prefs::kWebKitMinimumFontSize, 0)
                        min:0.0
                        max:18.0
                     suffix:@" px"
                 isFloating:NO
                      width:cardW
                   onChange:^(double v) {
                     PrefSetInt(prefs, prefs::kWebKitMinimumFontSize,
                                static_cast<int>(v));
                   }],
        [self makeSwitchRow:@"Always Show Full URLs"
                   subtitle:@"Include https:// and trivial subdomains in address displays"
                      value:PrefGetBool(prefs,
                                        omnibox::kPreventUrlElisionsInOmnibox,
                                        false)
                      width:cardW
                   onChange:^(BOOL v) {
                     PrefSetBool(prefs, omnibox::kPreventUrlElisionsInOmnibox,
                                 v);
                   }],
      ];
      y = [self appendSectionHeader:@"Theme & Typography"
                               rows:appRows
                             atYPos:y
                              width:cardW
                              leftX:leftX];
      break;
    }

    case 4: {  // Search Engine
      NSMutableArray<NSString*>* titles = [NSMutableArray array];
      auto providers = std::make_shared<std::vector<raw_ptr<TemplateURL>>>();
      NSInteger activeIdx = 0;
      TemplateURLService* turlService =
          _profile ? TemplateURLServiceFactory::GetForProfile(_profile)
                   : nullptr;
      if (turlService) {
        const TemplateURL* defaultProvider =
            turlService->GetDefaultSearchProvider();
        for (TemplateURL* turl : turlService->GetTemplateURLs()) {
          if (!turl || !turlService->ShowInDefaultList(turl)) {
            continue;
          }
          if (turl == defaultProvider) {
            activeIdx = static_cast<NSInteger>(providers->size());
          }
          providers->push_back(turl);
          [titles addObject:base::SysUTF16ToNSString(turl->short_name())];
        }
      }
      if (titles.count == 0) {
        [titles addObject:@"Google"];
      }
      NSArray* seRows = @[
        [self makePopupRow:@"Default Search Engine"
                  subtitle:@"Used when searching from the Liquid Glass address bar"
                     items:titles
             selectedIndex:activeIdx
                     width:cardW
                  onChange:^(NSInteger idx) {
                    if (turlService && idx >= 0 &&
                        idx < static_cast<NSInteger>(providers->size())) {
                      turlService->SetUserSelectedDefaultSearchProvider(
                          (*providers)[idx]);
                    }
                  }],
      ];
      y = [self appendSectionHeader:@"Address Bar Search"
                               rows:seRows
                             atYPos:y
                              width:cardW
                              leftX:leftX];
      break;
    }

    case 5: {  // Privacy & Security
      bool sbEnabled = PrefGetBool(prefs, "safebrowsing.enabled", true);
      bool sbEnhanced = PrefGetBool(prefs, "safebrowsing.enhanced", false);
      NSInteger sbIdx = !sbEnabled ? 2 : (sbEnhanced ? 0 : 1);

      int cookieMode = PrefGetInt(prefs, "profile.cookie_controls_mode", 1);
      NSInteger cookieIdx =
          (cookieMode == 0) ? 0 : ((cookieMode == 1) ? 2 : 1);

      NSArray* privRows = @[
        [self makePopupRow:@"Safe Browsing"
                  subtitle:@"Protection against dangerous sites and downloads"
                     items:@[
                       @"Enhanced Protection",
                       @"Standard Protection",
                       @"No Protection"
                     ]
             selectedIndex:sbIdx
                     width:cardW
                  onChange:^(NSInteger idx) {
                    if (idx == 0) {
                      PrefSetBool(prefs, "safebrowsing.enabled", true);
                      PrefSetBool(prefs, "safebrowsing.enhanced", true);
                    } else if (idx == 1) {
                      PrefSetBool(prefs, "safebrowsing.enabled", true);
                      PrefSetBool(prefs, "safebrowsing.enhanced", false);
                    } else {
                      PrefSetBool(prefs, "safebrowsing.enabled", false);
                      PrefSetBool(prefs, "safebrowsing.enhanced", false);
                    }
                  }],
        [self makeSwitchRow:@"Always Use Secure Connections"
                   subtitle:@"Upgrade navigations to HTTPS and warn before loading HTTP sites"
                      value:PrefGetBool(prefs, prefs::kHttpsOnlyModeEnabled,
                                        false)
                      width:cardW
                   onChange:^(BOOL v) {
                     PrefSetBool(prefs, prefs::kHttpsOnlyModeEnabled, v);
                   }],
        [self makePopupRow:@"Third-Party Cookies"
                  subtitle:@"Control cross-site cookie tracking"
                     items:@[
                       @"Allow Third-Party Cookies",
                       @"Block in Incognito",
                       @"Block All Third-Party Cookies"
                     ]
             selectedIndex:cookieIdx
                     width:cardW
                  onChange:^(NSInteger idx) {
                    int mode = (idx == 0) ? 0 : ((idx == 2) ? 1 : 2);
                    PrefSetInt(prefs, "profile.cookie_controls_mode", mode);
                  }],
        [self makeSwitchRow:@"Send a \"Do Not Track\" Request"
                   subtitle:@"Include the DNT header with browsing traffic"
                      value:PrefGetBool(prefs, prefs::kEnableDoNotTrack, false)
                      width:cardW
                   onChange:^(BOOL v) {
                     PrefSetBool(prefs, prefs::kEnableDoNotTrack, v);
                   }],
        [self makeButtonRow:@"Clear Browsing Data"
                   subtitle:@"Delete history, cookies, cache, and site data"
                buttonTitle:@"Clear Data…"
                      width:cardW
                   onAction:^{
                     __strong __typeof(weakSelf) s = weakSelf;
                     if (s && s->_browser) {
                       chrome::ExecuteCommand(s->_browser,
                                              IDC_CLEAR_BROWSING_DATA);
                     }
                   }],
      ];
      y = [self appendSectionHeader:@"Security & Tracking"
                               rows:privRows
                             atYPos:y
                              width:cardW
                              leftX:leftX];
      break;
    }

    case 6: {  // Autofill & Passwords
      NSArray* afRows = @[
        [self makeSwitchRow:@"Offer to Save Passwords"
                   subtitle:@"Save login credentials in Password Manager"
                      value:PrefGetBool(prefs, "credentials_enable_service",
                                        true)
                      width:cardW
                   onChange:^(BOOL v) {
                     PrefSetBool(prefs, "credentials_enable_service", v);
                   }],
        [self makeSwitchRow:@"Sign In Automatically"
                   subtitle:@"Automatically sign in to websites using stored credentials"
                      value:PrefGetBool(prefs, "credentials_enable_autosignin",
                                        true)
                      width:cardW
                   onChange:^(BOOL v) {
                     PrefSetBool(prefs, "credentials_enable_autosignin", v);
                   }],
        [self makeSwitchRow:@"Save and Fill Addresses"
                   subtitle:@"Includes names, phone numbers, email addresses, and shipping addresses"
                      value:PrefGetBool(prefs, "autofill.profile_enabled", true)
                      width:cardW
                   onChange:^(BOOL v) {
                     PrefSetBool(prefs, "autofill.profile_enabled", v);
                   }],
        [self makeSwitchRow:@"Save and Fill Payment Methods"
                   subtitle:@"Fills in payment forms with your saved cards"
                      value:PrefGetBool(prefs, "autofill.credit_card_enabled",
                                        true)
                      width:cardW
                   onChange:^(BOOL v) {
                     PrefSetBool(prefs, "autofill.credit_card_enabled", v);
                   }],
      ];
      y = [self appendSectionHeader:@"Credentials & Autofill"
                               rows:afRows
                             atYPos:y
                              width:cardW
                              leftX:leftX];
      break;
    }

    case 7: {  // Downloads
      std::string dlPath =
          PrefGetString(prefs, prefs::kDownloadDefaultDirectory, "");
      NSString* dlDisplay =
          dlPath.empty() ? @"~/Downloads" : base::SysUTF8ToNSString(dlPath);
      NSArray* dlRows = @[
        [self makeButtonRow:@"Download Location"
                   subtitle:dlDisplay
                buttonTitle:@"Change…"
                      width:cardW
                   onAction:^{
                     NSOpenPanel* panel = [NSOpenPanel openPanel];
                     panel.canChooseDirectories = YES;
                     panel.canChooseFiles = NO;
                     panel.canCreateDirectories = YES;
                     panel.prompt = @"Select";
                     [panel beginSheetModalForWindow:weakSelf.window
                                   completionHandler:^(NSModalResponse resp) {
                                     if (resp == NSModalResponseOK &&
                                         panel.URL.path) {
                                       PrefSetString(
                                           prefs,
                                           prefs::kDownloadDefaultDirectory,
                                           base::SysNSStringToUTF8(
                                               panel.URL.path));
                                       [weakSelf rebuildDetailPage];
                                     }
                                   }];
                   }],
        [self makeSwitchRow:@"Ask Where to Save Each File Before Downloading"
                   subtitle:nil
                      value:PrefGetBool(prefs, prefs::kPromptForDownload, false)
                      width:cardW
                   onChange:^(BOOL v) {
                     PrefSetBool(prefs, prefs::kPromptForDownload, v);
                   }],
      ];
      y = [self appendSectionHeader:@"Files"
                               rows:dlRows
                             atYPos:y
                              width:cardW
                              leftX:leftX];
      break;
    }

    case 8: {  // Performance
      int memState =
          PrefGetInt(localState, "performance_tuning.high_efficiency_mode.state",
                     2);
      NSInteger memIdx = (memState == 0) ? 0 : ((memState == 3) ? 2 : 1);

      int batState =
          PrefGetInt(localState, "performance_tuning.battery_saver_mode.state",
                     1);
      NSInteger batIdx = (batState == 0) ? 0 : ((batState == 2) ? 2 : 1);

      NSArray* perfRows = @[
        [self makePopupRow:@"Memory Saver"
                  subtitle:@"Frees up memory from inactive tabs"
                     items:@[ @"Off", @"Balanced", @"Maximum" ]
             selectedIndex:memIdx
                     width:cardW
                  onChange:^(NSInteger idx) {
                    int val = (idx == 0) ? 0 : ((idx == 2) ? 3 : 2);
                    PrefSetInt(localState,
                               "performance_tuning.high_efficiency_mode.state",
                               val);
                  }],
        [self makePopupRow:@"Energy Saver"
                  subtitle:@"Conserves battery power by limiting background activity and visual effects"
                     items:@[ @"Off", @"When Unplugged", @"Always On" ]
             selectedIndex:batIdx
                     width:cardW
                  onChange:^(NSInteger idx) {
                    int val = (idx == 0) ? 0 : ((idx == 2) ? 2 : 1);
                    PrefSetInt(localState,
                               "performance_tuning.battery_saver_mode.state",
                               val);
                  }],
      ];
      y = [self appendSectionHeader:@"Memory & Power"
                               rows:perfRows
                             atYPos:y
                              width:cardW
                              leftX:leftX];
      break;
    }

    case 9: {  // Languages
      NSArray* langRows = @[
        [self makeSwitchRow:@"Check Spelling While Typing"
                   subtitle:@"Highlight misspelled words in text fields"
                      value:PrefGetBool(prefs, "browser.enable_spellchecking",
                                        true)
                      width:cardW
                   onChange:^(BOOL v) {
                     PrefSetBool(prefs, "browser.enable_spellchecking", v);
                   }],
        [self makeSwitchRow:@"Offer to Translate Pages"
                   subtitle:@"Prompt to translate pages in languages you don't read"
                      value:PrefGetBool(prefs, "translate.enabled", true)
                      width:cardW
                   onChange:^(BOOL v) {
                     PrefSetBool(prefs, "translate.enabled", v);
                   }],
      ];
      y = [self appendSectionHeader:@"Spelling & Translation"
                               rows:langRows
                             atYPos:y
                              width:cardW
                              leftX:leftX];
      break;
    }
    }
  }

  CGFloat docH = std::max<CGFloat>(_detailScroll.bounds.size.height, y + 28.0);
  _detailDoc.frame = NSMakeRect(0.0, 0.0, availW, docH);
  CGFloat maxScrollY =
      std::max<CGFloat>(0.0, docH - _detailScroll.contentView.bounds.size.height);
  [_detailScroll.contentView
      scrollToPoint:NSMakePoint(0.0, std::clamp<CGFloat>(savedScrollY, 0.0, maxScrollY))];
  [_detailScroll reflectScrolledClipView:_detailScroll.contentView];
}

@end

// -----------------------------------------------------------------------------
// Objective-C entry point so app_controller_mac.mm can invoke without GN cycles
// -----------------------------------------------------------------------------
@interface LightNativeSettingsMenuBridge : NSObject
+ (void)openForProfilePtr:(NSValue*)profileValue;
@end

namespace {
LightNativeSettingsWindowController* __strong g_settings_controller = nil;

void ShowSettingsWindowImpl(Profile* profile, BrowserWindowInterface* browser) {
  if (!profile && browser) {
    profile = browser->GetProfile();
  }
  if (!g_settings_controller) {
    g_settings_controller = [[LightNativeSettingsWindowController alloc]
        initWithProfile:profile
                browser:browser];
  } else {
    [g_settings_controller updateContextWithProfile:profile browser:browser];
  }
  [g_settings_controller showWindow];
}
}  // namespace

@implementation LightNativeSettingsMenuBridge
+ (void)openForProfilePtr:(NSValue*)profileValue {
  Profile* profile = static_cast<Profile*>(profileValue.pointerValue);
  ShowSettingsWindowImpl(profile, nullptr);
}
@end

// static
void LightNativeSettingsController::ShowForBrowser(
    BrowserWindowInterface* browser) {
  ShowSettingsWindowImpl(browser ? browser->GetProfile() : nullptr, browser);
}

// static
void LightNativeSettingsController::ShowForBrowserToCategory(
    BrowserWindowInterface* browser,
    const std::string& category_title) {
  ShowSettingsWindowImpl(browser ? browser->GetProfile() : nullptr, browser);
  if (g_settings_controller && !category_title.empty()) {
    [g_settings_controller
        selectCategoryByTitle:base::SysUTF8ToNSString(category_title)];
  }
}

// static
void LightNativeSettingsController::ShowForProfile(Profile* profile) {
  ShowSettingsWindowImpl(profile, nullptr);
}
