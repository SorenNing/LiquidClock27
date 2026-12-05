#pragma once

static UIColor *LQCColorFromHexString(NSString *hex, UIColor *fallback);
static NSString *LQCHexStringFromColor(UIColor *color, BOOL includeAlpha);
static UIViewController *LQCNearestViewController(UIView *view);

static UIColor *LQCColorFromHexString(NSString *hex, UIColor *fallback) {
    if (![hex isKindOfClass:NSString.class]) return fallback;
    NSString *clean = [[hex stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]
        stringByReplacingOccurrencesOfString:@"#" withString:@""];
    unsigned int val = 0;
    if (clean.length == 6 && [[NSScanner scannerWithString:clean] scanHexInt:&val]) {
        return [UIColor colorWithRed:((val >> 16) & 255) / 255.0
                               green:((val >> 8) & 255) / 255.0
                                blue:(val & 255) / 255.0
                               alpha:1.0];
    }
    if (clean.length == 8 && [[NSScanner scannerWithString:clean] scanHexInt:&val]) {
        return [UIColor colorWithRed:((val >> 24) & 255) / 255.0
                               green:((val >> 16) & 255) / 255.0
                                blue:((val >> 8) & 255) / 255.0
                               alpha:(val & 255) / 255.0];
    }
    return fallback;
}

static NSString *LQCHexStringFromColor(UIColor *color, BOOL includeAlpha) {
    CGFloat r = 1.0, g = 1.0, b = 1.0, a = 1.0;
    if (![color getRed:&r green:&g blue:&b alpha:&a]) {
        CGFloat w = 1.0;
        if ([color getWhite:&w alpha:&a]) { r = g = b = w; }
    }
    int ir = (int)llround(fmin(fmax(r, 0.0), 1.0) * 255.0);
    int ig = (int)llround(fmin(fmax(g, 0.0), 1.0) * 255.0);
    int ib = (int)llround(fmin(fmax(b, 0.0), 1.0) * 255.0);
    int ia = (int)llround(fmin(fmax(a, 0.0), 1.0) * 255.0);
    if (!includeAlpha || ia >= 255) {
        return [NSString stringWithFormat:@"#%02X%02X%02X", ir, ig, ib];
    }
    return [NSString stringWithFormat:@"#%02X%02X%02X%02X", ir, ig, ib, ia];
}

static UIViewController *LQCNearestViewController(UIView *view) {
    for (UIResponder *r = view.nextResponder; r; r = r.nextResponder) {
        if ([r isKindOfClass:UIViewController.class]) return (UIViewController *)r;
    }
    return nil;
}

@interface LQCGradientCell : PSTableCell <UIColorPickerViewControllerDelegate> {
    NSMutableArray<UIButton *> *_swatches;
    NSInteger _activeIndex;
}
@end

@implementation LQCGradientCell

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier specifier:(PSSpecifier *)specifier {
    if ((self = [super initWithStyle:style reuseIdentifier:reuseIdentifier specifier:specifier])) {
        self.selectionStyle = UITableViewCellSelectionStyleNone;
        _activeIndex = -1;
        _swatches = [NSMutableArray arrayWithCapacity:5];
        UIStackView *stack = [[UIStackView alloc] init];
        stack.axis = UILayoutConstraintAxisHorizontal;
        stack.distribution = UIStackViewDistributionFillEqually;
        stack.spacing = 10.0;
        stack.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:stack];

        for (NSInteger i = 0; i < 5; ++i) {
            UIButton *btn = [UIButton buttonWithType:UIButtonTypeCustom];
            btn.tag = i;
            btn.layer.cornerRadius = 10.0;
            btn.layer.cornerCurve = kCACornerCurveContinuous;
            btn.layer.borderWidth = 1.0;
            btn.layer.borderColor = [UIColor.separatorColor CGColor];
            [btn addTarget:self action:@selector(swatchTapped:) forControlEvents:UIControlEventTouchUpInside];
            [_swatches addObject:btn];
            [stack addArrangedSubview:btn];
        }
        UILayoutGuide *margin = self.contentView.layoutMarginsGuide;
        [NSLayoutConstraint activateConstraints:@[
            [stack.leadingAnchor constraintEqualToAnchor:margin.leadingAnchor],
            [stack.trailingAnchor constraintEqualToAnchor:margin.trailingAnchor],
            [stack.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:8.0],
            [stack.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-8.0],
        ]];
        [self reloadSwatches];
    }
    return self;
}

- (void)reloadSwatches {
    NSArray<NSString *> *defs = @[@"#3DDEFA", @"#4F80FF", @"#AD57FF", @"#FF5CB3", @"#FFBA63"];
    for (NSInteger i = 0; i < 5; ++i) {
        NSString *key = [NSString stringWithFormat:@"LQC.Rainbow.Color.%ld", (long)i];
        id val = LQCReadPrefValue(@"com.ning.liquidclock", key);
        NSString *hex = [val isKindOfClass:NSString.class] && [(NSString *)val length] ? (NSString *)val : defs[(NSUInteger)i];
        _swatches[(NSUInteger)i].backgroundColor = LQCColorFromHexString(hex, UIColor.whiteColor);
    }
}

- (void)refreshCellContentsWithSpecifier:(PSSpecifier *)specifier {
    [super refreshCellContentsWithSpecifier:specifier];
    [self reloadSwatches];
}

- (void)swatchTapped:(UIButton *)sender {
    _activeIndex = sender.tag;
    UIColorPickerViewController *picker = [[UIColorPickerViewController alloc] init];
    picker.delegate = self;
    picker.supportsAlpha = NO;
    picker.selectedColor = sender.backgroundColor ?: UIColor.whiteColor;
    UIViewController *vc = LQCNearestViewController(self);
    [vc presentViewController:picker animated:YES completion:nil];
}

- (void)colorPickerViewControllerDidSelectColor:(UIColorPickerViewController *)viewController {
    if (_activeIndex < 0 || _activeIndex >= 5) return;
    NSString *key = [NSString stringWithFormat:@"LQC.Rainbow.Color.%ld", (long)_activeIndex];
    NSString *hex = LQCHexStringFromColor(viewController.selectedColor, NO);
    _swatches[(NSUInteger)_activeIndex].backgroundColor = viewController.selectedColor;
    LQCWritePrefValue(@"com.ning.liquidclock", key, hex);
    LQCWritePrefValue(@"com.ning.liquidclock", @"LQC.Rainbow.Enabled", @YES);
    LQCWritePrefValue(@"com.ning.liquidclock", @"LQC.CustomColor.Enabled", @NO);
    LQCPostPrefsChanged();
}

- (void)colorPickerViewControllerDidFinish:(UIColorPickerViewController *)viewController {
    (void)viewController;
    _activeIndex = -1;
}

@end

@interface LQCSolidColorCell : PSTableCell <UIColorPickerViewControllerDelegate> {
    UIImageView *_iconView;
    UILabel *_titleLabel;
    UIView *_swatchView;
}
@end

@implementation LQCSolidColorCell

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier specifier:(PSSpecifier *)specifier {
    if ((self = [super initWithStyle:style reuseIdentifier:reuseIdentifier specifier:specifier])) {
        self.selectionStyle = UITableViewCellSelectionStyleDefault;
        _iconView = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"eyedropper"]];
        _iconView.tintColor = UIColor.systemBlueColor;
        _iconView.contentMode = UIViewContentModeScaleAspectFit;
        _iconView.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:_iconView];

        _titleLabel = [[UILabel alloc] init];
        _titleLabel.text = [specifier propertyForKey:@"label"] ?: @"选择自定义颜色";
        _titleLabel.font = [UIFont systemFontOfSize:16.0];
        _titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:_titleLabel];

        _swatchView = [[UIView alloc] init];
        _swatchView.layer.cornerRadius = 14.0;
        _swatchView.layer.borderWidth = 1.0;
        _swatchView.layer.borderColor = UIColor.separatorColor.CGColor;
        _swatchView.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:_swatchView];

        UILayoutGuide *margin = self.contentView.layoutMarginsGuide;
        [NSLayoutConstraint activateConstraints:@[
            [_iconView.leadingAnchor constraintEqualToAnchor:margin.leadingAnchor],
            [_iconView.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor],
            [_iconView.widthAnchor constraintEqualToConstant:22.0],
            [_iconView.heightAnchor constraintEqualToConstant:22.0],

            [_titleLabel.leadingAnchor constraintEqualToAnchor:_iconView.trailingAnchor constant:12.0],
            [_titleLabel.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor],

            [_swatchView.trailingAnchor constraintEqualToAnchor:margin.trailingAnchor],
            [_swatchView.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor],
            [_swatchView.widthAnchor constraintEqualToConstant:28.0],
            [_swatchView.heightAnchor constraintEqualToConstant:28.0],
        ]];
        [self reloadSwatch];
    }
    return self;
}

- (void)reloadSwatch {
    id val = LQCReadPrefValue(@"com.ning.liquidclock", @"LQC.CustomColor.Hex");
    NSString *hex = [val isKindOfClass:NSString.class] && [(NSString *)val length] ? (NSString *)val : @"#FFFFFF";
    _swatchView.backgroundColor = LQCColorFromHexString(hex, UIColor.whiteColor);
}

- (void)refreshCellContentsWithSpecifier:(PSSpecifier *)specifier {
    [super refreshCellContentsWithSpecifier:specifier];
    [self reloadSwatch];
}

- (void)setSelected:(BOOL)selected animated:(BOOL)animated {
    [super setSelected:selected animated:animated];
    if (!selected) return;
    UIColorPickerViewController *picker = [[UIColorPickerViewController alloc] init];
    picker.delegate = self;
    picker.supportsAlpha = YES;
    picker.selectedColor = _swatchView.backgroundColor ?: UIColor.whiteColor;
    [LQCNearestViewController(self) presentViewController:picker animated:YES completion:nil];
}

- (void)colorPickerViewControllerDidSelectColor:(UIColorPickerViewController *)viewController {
    _swatchView.backgroundColor = viewController.selectedColor;
    NSString *hex = LQCHexStringFromColor(viewController.selectedColor, YES);
    LQCWritePrefValue(@"com.ning.liquidclock", @"LQC.CustomColor.Hex", hex);
    LQCWritePrefValue(@"com.ning.liquidclock", @"LQC.CustomColor.Enabled", @YES);
    LQCWritePrefValue(@"com.ning.liquidclock", @"LQC.Rainbow.Enabled", @NO);
    LQCPostPrefsChanged();
}

@end
