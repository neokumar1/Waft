// Makes Assets.car from Support/AppIcon.icon on a Mac without Xcode. See scripts/icon.sh.
//
//     compile-icon <AppIcon.icon> <Assets.car>
//
// Apple's own tool for this comes only with Xcode. This one uses CoreUI, the part of macOS that
// reads and writes these files, which isn't documented and may change. It's used to make the
// file, never by Waft itself. It understands what Waft's icon needs and stops at anything else.

#import <Foundation/Foundation.h>
#import <dlfcn.h>
#import <objc/runtime.h>

typedef struct { uint16_t attribute, value; } KeyToken;

@interface CSIGenerator : NSObject
@property(copy) NSString *name;
@property(copy) NSString *utiType;
@property int16_t colorSpaceID;
@property unsigned int scaleFactor;
@property double opacity;
- (instancetype)initWithColorNamed:(NSString *)name colorSpaceID:(uint64_t)space components:(NSArray *)components;
- (instancetype)initWithGradientNamed:(NSString *)name type:(int64_t)type startPoint:(CGPoint)start endPoint:(CGPoint)end colorNames:(NSArray *)colors colorStops:(NSArray *)stops;
- (instancetype)initWithRawData:(NSData *)data pixelFormat:(unsigned int)format layout:(int16_t)layout;
- (instancetype)initWithLayerStackData:(NSData *)data type:(int64_t)type withCanvasSize:(CGSize)size;
- (void)addLayerReference:(id)layer;
- (NSData *)CSIRepresentationWithCompression:(BOOL)compress;
@end

@interface CUIRenditionKey : NSObject
- (instancetype)initWithKeyList:(const KeyToken *)list;
@end

@interface CUIRenditionLayerReference : NSObject
@property CGRect frame;
@property double opacity, translucency, shadowOpacity;
@property int64_t shadowStyle;
@property int blendMode;
@property BOOL hasLightingEffects, hasSpecular, gathersSpecularByElement;
@property(retain) CUIRenditionKey *referenceKey;
@property(copy) NSString *layerName, *gradientOrColorName;
@end

@interface CUIMutableCommonAssetStorage : NSObject
- (instancetype)initWithPath:(NSString *)path;
- (void)setKeyFormatData:(NSData *)data;
- (void)setStorageVersion:(unsigned int)version;
- (void)setSchemaVersion:(unsigned int)version;
- (void)setColorSpaceID:(unsigned int)space;
- (void)setKeySemantics:(int)semantics;
- (void)setDeploymentPlatform:(NSString *)platform;
- (void)setDeploymentPlatformVersion:(NSString *)version;
- (void)setAppearanceIdentifier:(uint16_t)identifier forName:(NSString *)name;
- (void)setRenditionKey:(const KeyToken *)key hotSpot:(CGPoint)spot forName:(const char *)name;
- (BOOL)setAsset:(NSData *)asset forKey:(NSData *)key;
- (void)setRenditionCount:(unsigned int)count;
- (BOOL)writeToDiskAndCompact:(BOOL)compact;
@end

#define NEW(name) [objc_getClass(#name) alloc]

static void stop(NSString *message) {
    fprintf(stderr, "%s\n", message.UTF8String);
    exit(1);
}

// How a picture is found: what kind it is, its number, its look and its scale.
enum { AttributeAppearance = 7, AttributeElement = 1, AttributePart = 2, AttributeScale = 12, AttributeIdentifier = 17 };
enum { PartVector = 181, PartColor = 217, PartStack = 245, PartGroup = 246, PartGradient = 247 };
enum { LayoutVector = 9, LayoutStack = 1019, LayoutGroup = 1020 };
enum { ShadowLayerColor = 2, ShadowNeutral = 3 };
enum { SpaceSRGB = 1, SpaceDisplayP3 = 3 };
static const uint32_t keyFormat[] = {'kfmt', 0, 15, 7, 1, 2, 17, 8, 9, 10, 14, 12, 24, 19, 18, 25, 26, 27};

static CUIMutableCommonAssetStorage *storage;
static NSMutableDictionary<NSString *, NSNumber *> *identifiers;
static unsigned int count;

static uint16_t identifier(NSString *name) {
    if (!identifiers[name]) identifiers[name] = @(1000 + identifiers.count);
    return identifiers[name].unsignedShortValue;
}

static void fill(KeyToken key[6], NSString *name, uint16_t part, uint16_t appearance) {
    KeyToken all[] = {{AttributeElement, 85}, {AttributePart, part}, {AttributeIdentifier, identifier(name)},
                      {AttributeScale, 1}, {AttributeAppearance, appearance}, {0, 0}};
    memcpy(key, all, sizeof all);
}

static void add(CSIGenerator *generator, NSString *name, uint16_t part, uint16_t appearance) {
    NSData *data = [generator CSIRepresentationWithCompression:YES];
    if (!data.length) stop([NSString stringWithFormat:@"macOS couldn’t make “%@”.", name]);
    KeyToken key[6];
    fill(key, name, part, appearance);
    uint16_t values[15] = {0};
    for (int i = 0; i < 15; i++) {
        for (KeyToken *token = key; token->attribute; token++) if (token->attribute == keyFormat[3 + i]) values[i] = token->value;
    }
    if (![storage setAsset:data forKey:[NSData dataWithBytes:values length:sizeof values]]) stop([NSString stringWithFormat:@"macOS couldn’t save “%@”.", name]);
    count++;
    KeyToken base[] = {key[0], key[1], key[2], {0, 0}};
    [storage setRenditionKey:base hotSpot:CGPointZero forName:name.UTF8String];
}

/// The value for one look: its own if it has one, and otherwise the one without a look.
static id value(NSDictionary *thing, NSString *key, NSString *look) {
    id found = thing[key];
    for (NSDictionary *choice in thing[[key stringByAppendingString:@"-specializations"]]) {
        NSString *appearance = choice[@"appearance"];
        if (!appearance && !found) found = choice[@"value"];
        if ([appearance isEqual:look]) return choice[@"value"];
    }
    return found;
}

static NSString *addColor(NSString *text) {
    NSArray *halves = [text componentsSeparatedByString:@":"];
    NSMutableArray *parts = [NSMutableArray array];
    for (NSString *part in [halves.lastObject componentsSeparatedByString:@","]) [parts addObject:@(part.doubleValue)];
    BOOL isP3 = [halves.firstObject isEqual:@"display-p3"];
    if (parts.count != 4 || (!isP3 && ![halves.firstObject isEqual:@"srgb"])) stop([@"Unknown colour: " stringByAppendingString:text]);
    NSString *name = [@"AppIcon_Assets/Color-" stringByAppendingString:text];
    if (!identifiers[name]) add([NEW(CSIGenerator) initWithColorNamed:name colorSpaceID:isP3 ? SpaceDisplayP3 : SpaceSRGB components:parts], name, PartColor, 0);
    return name;
}

/// Saves a gradient, from top to bottom, and returns its name.
static NSString *addFill(id fill) {
    NSArray *colors = [fill isKindOfClass:NSDictionary.class] ? fill[@"linear-gradient"] : nil;
    // The dark background that macOS gives icons that don't bring their own.
    if ([fill isEqual:@"system-dark"]) colors = @[@"srgb:0.19200,0.19200,0.19200,1.00000", @"srgb:0.07800,0.07800,0.07800,1.00000"];
    if (colors.count != 2) stop([NSString stringWithFormat:@"Unknown fill: %@", fill]);
    // macOS knows its own background by name and may draw it differently.
    NSString *name = [fill isEqual:@"system-dark"] ? @"AppIcon_Assets/system-dark"
        : [@"AppIcon_Assets/Gradient-" stringByAppendingString:[colors componentsJoinedByString:@"-"]];
    if (!identifiers[name]) {
        NSArray *names = @[addColor(colors[0]), addColor(colors[1])];
        add([NEW(CSIGenerator) initWithGradientNamed:name type:1 startPoint:CGPointMake(0.5, 0) endPoint:CGPointMake(0.5, 1) colorNames:names colorStops:@[@0, @1]],
            name, PartGradient, 0);
    }
    return name;
}

static CUIRenditionLayerReference *reference(NSString *name, uint16_t part, uint16_t appearance) {
    CUIRenditionLayerReference *layer = [NEW(CUIRenditionLayerReference) init];
    KeyToken key[6];
    fill(key, name, part, appearance);
    layer.referenceKey = [NEW(CUIRenditionKey) initWithKeyList:key];
    layer.layerName = name;
    layer.opacity = 1;
    return layer;
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc != 3) stop(@"Usage: compile-icon <AppIcon.icon> <Assets.car>");
        if (!dlopen("/System/Library/PrivateFrameworks/CoreUI.framework/CoreUI", RTLD_NOW)) stop(@"This macOS has no CoreUI.");
        for (NSString *name in @[@"CSIGenerator", @"CUIRenditionKey", @"CUIRenditionLayerReference", @"CUIMutableCommonAssetStorage"]) {
            if (!NSClassFromString(name)) stop([@"This macOS can’t make icons. Missing: " stringByAppendingString:name]);
        }
        NSString *source = @(argv[1]), *target = @(argv[2]);
        NSData *json = [NSData dataWithContentsOfFile:[source stringByAppendingPathComponent:@"icon.json"]];
        NSDictionary *icon = json ? [NSJSONSerialization JSONObjectWithData:json options:0 error:nil] : nil;
        if (!icon) stop([@"Can’t read " stringByAppendingString:source]);
        [NSFileManager.defaultManager removeItemAtPath:target error:nil];

        identifiers = [NSMutableDictionary dictionary];
        storage = [NEW(CUIMutableCommonAssetStorage) initWithPath:target];
        [storage setKeyFormatData:[NSData dataWithBytes:keyFormat length:sizeof keyFormat]];
        [storage setStorageVersion:17];
        [storage setSchemaVersion:2];
        [storage setColorSpaceID:1];
        [storage setKeySemantics:2];
        [storage setDeploymentPlatform:@"macosx"];
        [storage setDeploymentPlatformVersion:@"26.0"];

        CGSize canvas = CGSizeMake(1024, 1024);
        // The tinted look also serves the clear one. macOS draws the glass and the tint itself.
        NSArray *looks = @[@[@"light", @"NSAppearanceNameAqua", @8], @[@"dark", @"NSAppearanceNameDarkAqua", @1], @[@"tinted", @"ISAppearanceTintable", @10]];
        [storage setAppearanceIdentifier:0 forName:@"NSAppearanceNameSystem"];
        for (NSArray *look in looks) [storage setAppearanceIdentifier:[look[2] unsignedShortValue] forName:look[1]];

        NSArray<NSDictionary *> *groups = [icon[@"groups"] reverseObjectEnumerator].allObjects;
        for (NSArray *look in looks) {
            NSString *lookName = look[0];
            uint16_t appearance = [look[2] unsignedShortValue];
            // From back to front, while the .icon lists them from front to back.
            CSIGenerator *stack = [NEW(CSIGenerator) initWithLayerStackData:nil type:LayoutStack withCanvasSize:canvas];
            stack.name = @"AppIcon.iconstack";
            stack.scaleFactor = 1;
            stack.opacity = 1;
            NSString *background = addFill(value(icon, @"fill", lookName));
            [stack addLayerReference:reference(background, PartGradient, 0)];

            for (NSUInteger index = 0; index < groups.count; index++) {
                NSDictionary *group = groups[index];
                NSString *groupName = index ? [NSString stringWithFormat:@"AppIcon/Group %lu", index + 1] : @"AppIcon/Group";
                CSIGenerator *made = [NEW(CSIGenerator) initWithLayerStackData:nil type:LayoutGroup withCanvasSize:CGSizeZero];
                made.name = @"IconGroup";
                made.scaleFactor = 1;
                made.opacity = 1;
                for (NSDictionary *layer in [group[@"layers"] reverseObjectEnumerator]) {
                    NSString *file = layer[@"image-name"], *name = [@"AppIcon_Assets/" stringByAppendingString:file.stringByDeletingPathExtension];
                    if (!identifiers[name]) {
                        NSData *svg = [NSData dataWithContentsOfFile:[NSString pathWithComponents:@[source, @"Assets", file]]];
                        if (!svg) stop([@"Can’t read " stringByAppendingString:file]);
                        CSIGenerator *shape = [NEW(CSIGenerator) initWithRawData:svg pixelFormat:'SVG ' layout:LayoutVector];
                        shape.name = @"image.svg";
                        shape.scaleFactor = 1;
                        shape.opacity = 1;
                        shape.utiType = @"public.svg-image";
                        shape.colorSpaceID = SpaceDisplayP3;
                        add(shape, name, PartVector, 0);
                    }
                    CUIRenditionLayerReference *part = reference(name, PartVector, 0);
                    part.frame = (CGRect){CGPointZero, canvas};
                    part.gradientOrColorName = addFill(value(layer, @"fill", lookName));
                    part.hasLightingEffects = YES;
                    [made addLayerReference:part];
                }
                add(made, groupName, PartGroup, appearance);

                CUIRenditionLayerReference *part = reference(groupName, PartGroup, 0);
                NSDictionary *shadow = value(group, @"shadow", lookName), *translucency = value(group, @"translucency", lookName);
                part.shadowStyle = [shadow[@"kind"] isEqual:@"layer-color"] ? ShadowLayerColor : ShadowNeutral;
                part.shadowOpacity = [shadow[@"opacity"] doubleValue];
                part.hasSpecular = [value(group, @"specular", lookName) boolValue];
                part.translucency = [translucency[@"enabled"] boolValue] ? [translucency[@"value"] doubleValue] : 0;
                part.gathersSpecularByElement = [group[@"lighting"] isEqual:@"individual"];
                [stack addLayerReference:part];
            }
            add(stack, @"AppIcon", PartStack, appearance);
        }
        [storage setRenditionCount:count];
        if (![storage writeToDiskAndCompact:YES]) stop(@"macOS couldn’t save the file.");
    }
    return 0;
}
