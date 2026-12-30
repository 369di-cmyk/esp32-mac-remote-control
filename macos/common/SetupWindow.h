// Shared window pieces for the two Mac helpers: a heading, grouped setup rows and a footer.
// Header-only so each helper still builds from a single source file.
#import <Cocoa/Cocoa.h>

typedef NS_ENUM(NSInteger, SetupState) { SetupWaiting, SetupReady, SetupNeedsAttention };

static NSImage *SetupSymbol(NSString *name, NSString *label) {
    return [NSImage imageWithSystemSymbolName:name accessibilityDescription:label];
}

/// One line of a group: state icon, title, explanation, and a control on the trailing side.
@interface SetupRow : NSStackView
@property(strong) NSImageView *icon;
@property(strong) NSTextField *detail;
- (void)show:(SetupState)state detail:(NSString *)detail;
@end

@implementation SetupRow

+ (instancetype)rowWithTitle:(NSString *)title accessory:(NSView *)accessory {
    SetupRow *row = [[self alloc] initWithFrame:NSZeroRect];
    row.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    row.alignment = NSLayoutAttributeCenterY;
    row.distribution = NSStackViewDistributionFill;
    row.spacing = 10;
    row.edgeInsets = NSEdgeInsetsMake(10, 14, 10, 14);

    row.icon = [[NSImageView alloc] initWithFrame:NSZeroRect];
    row.icon.symbolConfiguration = [NSImageSymbolConfiguration configurationWithPointSize:17
                                                                                   weight:NSFontWeightMedium];
    [row.icon.widthAnchor constraintEqualToConstant:24].active = YES;

    NSTextField *heading = [NSTextField labelWithString:title];
    row.detail = [NSTextField wrappingLabelWithString:@""];
    row.detail.font = [NSFont systemFontOfSize:11];
    row.detail.textColor = NSColor.secondaryLabelColor;
    row.detail.selectable = NO;
    NSStackView *text = [NSStackView stackViewWithViews:@[ heading, row.detail ]];
    text.orientation = NSUserInterfaceLayoutOrientationVertical;
    text.alignment = NSLayoutAttributeLeading;
    text.spacing = 2;
    [text setContentHuggingPriority:NSLayoutPriorityDefaultLow - 1
                     forOrientation:NSLayoutConstraintOrientationHorizontal];

    [row addArrangedSubview:row.icon];
    [row addArrangedSubview:text];
    if (accessory) {
        [accessory setContentHuggingPriority:NSLayoutPriorityRequired
                              forOrientation:NSLayoutConstraintOrientationHorizontal];
        [accessory setContentCompressionResistancePriority:NSLayoutPriorityRequired
                                            forOrientation:NSLayoutConstraintOrientationHorizontal];
        [row addArrangedSubview:accessory];
    }
    [row show:SetupWaiting detail:@""];
    return row;
}

- (void)show:(SetupState)state detail:(NSString *)detail {
    NSString *symbol = @"circle.dotted", *label = @"等待中";
    NSColor *tint = NSColor.secondaryLabelColor;
    if (state == SetupReady) {
        symbol = @"checkmark.circle.fill";
        label = @"已就绪";
        tint = NSColor.systemGreenColor;
    } else if (state == SetupNeedsAttention) {
        symbol = @"exclamationmark.triangle.fill";
        label = @"需要处理";
        tint = NSColor.systemOrangeColor;
    }
    self.icon.image = SetupSymbol(symbol, label);
    self.icon.contentTintColor = tint;
    if (![self.detail.stringValue isEqualToString:detail]) self.detail.stringValue = detail;
}

@end

/// Rows in one rounded group with hairlines between them, like System Settings.
static NSView *SetupGroup(NSArray<NSView *> *rows) {
    NSStackView *stack = [[NSStackView alloc] initWithFrame:NSZeroRect];
    stack.orientation = NSUserInterfaceLayoutOrientationVertical;
    stack.alignment = NSLayoutAttributeLeading;
    stack.distribution = NSStackViewDistributionFill;
    stack.spacing = 0;
    for (NSView *row in rows) {
        if (row != rows.firstObject) {
            NSBox *line = [[NSBox alloc] initWithFrame:NSZeroRect];
            line.boxType = NSBoxSeparator;
            [stack addArrangedSubview:line];
            [line.leadingAnchor constraintEqualToAnchor:stack.leadingAnchor constant:48].active = YES;
            [line.trailingAnchor constraintEqualToAnchor:stack.trailingAnchor].active = YES;
        }
        [stack addArrangedSubview:row];
        [row.widthAnchor constraintEqualToAnchor:stack.widthAnchor].active = YES;
    }
    NSBox *box = [[NSBox alloc] initWithFrame:NSZeroRect];
    box.boxType = NSBoxCustom;
    box.titlePosition = NSNoTitle;
    box.cornerRadius = 10;
    box.borderColor = NSColor.separatorColor;
    box.fillColor = NSColor.controlBackgroundColor;
    box.contentViewMargins = NSZeroSize;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [box.contentView addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
        [stack.topAnchor constraintEqualToAnchor:box.contentView.topAnchor],
        [stack.bottomAnchor constraintEqualToAnchor:box.contentView.bottomAnchor],
        [stack.leadingAnchor constraintEqualToAnchor:box.contentView.leadingAnchor],
        [stack.trailingAnchor constraintEqualToAnchor:box.contentView.trailingAnchor],
    ]];
    return box;
}

static NSView *SetupHeading(NSString *symbol, NSString *title, NSString *subtitle) {
    NSImageView *icon = [NSImageView imageViewWithImage:SetupSymbol(symbol, nil)];
    icon.symbolConfiguration = [NSImageSymbolConfiguration configurationWithPointSize:30 weight:NSFontWeightRegular];
    icon.contentTintColor = NSColor.controlAccentColor;
    [icon.widthAnchor constraintEqualToConstant:44].active = YES;
    NSTextField *name = [NSTextField labelWithString:title];
    name.font = [NSFont systemFontOfSize:17 weight:NSFontWeightBold];
    NSTextField *about = [NSTextField wrappingLabelWithString:subtitle];
    about.textColor = NSColor.secondaryLabelColor;
    about.selectable = NO;
    NSStackView *text = [NSStackView stackViewWithViews:@[ name, about ]];
    text.orientation = NSUserInterfaceLayoutOrientationVertical;
    text.alignment = NSLayoutAttributeLeading;
    text.spacing = 3;
    NSStackView *heading = [NSStackView stackViewWithViews:@[ icon, text ]];
    heading.alignment = NSLayoutAttributeCenterY;
    heading.spacing = 12;
    return heading;
}

/// Buttons on one line; the last one is the default button at the trailing edge.
static NSView *SetupFooter(NSArray<NSView *> *leading, NSButton *done) {
    done.keyEquivalent = @"\r";
    NSStackView *footer = [[NSStackView alloc] initWithFrame:NSZeroRect];
    for (NSView *view in leading) [footer addView:view inGravity:NSStackViewGravityLeading];
    [footer addView:done inGravity:NSStackViewGravityTrailing];
    return footer;
}

static NSWindow *SetupWindow(NSString *title, CGFloat width, NSArray<NSView *> *sections) {
    NSStackView *content = [NSStackView stackViewWithViews:sections];
    content.orientation = NSUserInterfaceLayoutOrientationVertical;
    content.alignment = NSLayoutAttributeLeading;
    content.distribution = NSStackViewDistributionFill;
    content.spacing = 16;
    content.edgeInsets = NSEdgeInsetsMake(20, 20, 20, 20);
    for (NSView *section in sections)
        [section.widthAnchor constraintEqualToAnchor:content.widthAnchor constant:-40].active = YES;
    [content.widthAnchor constraintEqualToConstant:width].active = YES;

    NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, width, 100)
                                                   styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable
                                                     backing:NSBackingStoreBuffered
                                                       defer:NO];
    window.title = title;
    window.releasedWhenClosed = NO;
    NSView *root = window.contentView;
    content.translatesAutoresizingMaskIntoConstraints = NO;
    [root addSubview:content];
    // Pinned on every side, so the window grows when a row's explanation needs another line.
    [NSLayoutConstraint activateConstraints:@[
        [content.topAnchor constraintEqualToAnchor:root.topAnchor],
        [content.bottomAnchor constraintEqualToAnchor:root.bottomAnchor],
        [content.leadingAnchor constraintEqualToAnchor:root.leadingAnchor],
        [content.trailingAnchor constraintEqualToAnchor:root.trailingAnchor],
    ]];
    [window layoutIfNeeded];
    [window setContentSize:content.fittingSize];
    [window center];
    return window;
}
