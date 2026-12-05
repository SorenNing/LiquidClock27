#pragma once

@interface LQCSliderCell : PSTableCell {
    UIImageView *_iconView;
    UILabel *_titleLabel;
    UILabel *_valueLabel;
    UISlider *_slider;
    BOOL _hasKey;
    NSString *_prefKey;
    NSString *_domain;
    double _minValue;
    double _maxValue;
    double _defaultValue;
    NSInteger _decimals;
    NSString *_suffix;
    CFTimeInterval _lastPostTime;
}
@end

static id LQCReadPrefValue(NSString *domain, NSString *key);
static void LQCWritePrefValue(NSString *domain, NSString *key, id value);
static void LQCPostPrefsChanged(void);

@implementation LQCSliderCell

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier specifier:(PSSpecifier *)specifier {
    if ((self = [super initWithStyle:style reuseIdentifier:reuseIdentifier specifier:specifier])) {
        self.selectionStyle = UITableViewCellSelectionStyleNone;
        _lastPostTime = 0.0;

        _iconView = [[UIImageView alloc] init];
        _iconView.contentMode = UIViewContentModeScaleAspectFit;
        _iconView.tintColor = UIColor.systemBlueColor;
        _iconView.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:_iconView];

        _titleLabel = [[UILabel alloc] init];
        _titleLabel.font = [UIFont systemFontOfSize:15.0 weight:UIFontWeightMedium];
        _titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:_titleLabel];

        _valueLabel = [[UILabel alloc] init];
        _valueLabel.font = [UIFont monospacedDigitSystemFontOfSize:14.0 weight:UIFontWeightSemibold];
        _valueLabel.textColor = UIColor.secondaryLabelColor;
        _valueLabel.textAlignment = NSTextAlignmentRight;
        _valueLabel.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:_valueLabel];

        _slider = [[UISlider alloc] init];
        _slider.translatesAutoresizingMaskIntoConstraints = NO;
        [_slider addTarget:self action:@selector(sliderChanged:) forControlEvents:UIControlEventValueChanged];
        [_slider addTarget:self action:@selector(sliderFinished:) forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel];
        [self.contentView addSubview:_slider];

        UILayoutGuide *margin = self.contentView.layoutMarginsGuide;
        [NSLayoutConstraint activateConstraints:@[
            [_iconView.leadingAnchor constraintEqualToAnchor:margin.leadingAnchor],
            [_iconView.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:12.0],
            [_iconView.widthAnchor constraintEqualToConstant:20.0],
            [_iconView.heightAnchor constraintEqualToConstant:20.0],

            [_titleLabel.leadingAnchor constraintEqualToAnchor:_iconView.trailingAnchor constant:10.0],
            [_titleLabel.centerYAnchor constraintEqualToAnchor:_iconView.centerYAnchor],
            [_titleLabel.trailingAnchor constraintLessThanOrEqualToAnchor:_valueLabel.leadingAnchor constant:-8.0],

            [_valueLabel.trailingAnchor constraintEqualToAnchor:margin.trailingAnchor],
            [_valueLabel.centerYAnchor constraintEqualToAnchor:_iconView.centerYAnchor],

            [_slider.leadingAnchor constraintEqualToAnchor:margin.leadingAnchor],
            [_slider.trailingAnchor constraintEqualToAnchor:margin.trailingAnchor],
            [_slider.topAnchor constraintEqualToAnchor:_iconView.bottomAnchor constant:8.0],
            [_slider.bottomAnchor constraintLessThanOrEqualToAnchor:self.contentView.bottomAnchor constant:-10.0],
        ]];

        [self refreshCellContentsWithSpecifier:specifier];
    }
    return self;
}

- (void)refreshCellContentsWithSpecifier:(PSSpecifier *)specifier {
    [super refreshCellContentsWithSpecifier:specifier];
    if (!specifier) return;
    _prefKey = [[specifier propertyForKey:@"key"] copy];
    _domain = [[specifier propertyForKey:@"defaults"] copy] ?: @"com.ning.liquidclock";
    _hasKey = _prefKey.length > 0;
    NSNumber *minNum = [specifier propertyForKey:@"min"];
    NSNumber *maxNum = [specifier propertyForKey:@"max"];
    NSNumber *defNum = [specifier propertyForKey:@"default"];
    NSNumber *decNum = [specifier propertyForKey:@"valueDecimals"];
    _minValue = minNum ? minNum.doubleValue : 0.0;
    _maxValue = maxNum ? maxNum.doubleValue : 100.0;
    _defaultValue = defNum ? defNum.doubleValue : _minValue;
    _decimals = decNum ? decNum.integerValue : 0;
    _suffix = [[specifier propertyForKey:@"valueSuffix"] copy] ?: @"";

    NSString *title = [specifier propertyForKey:@"sliderTitle"] ?: [specifier propertyForKey:@"label"] ?: @"";
    _titleLabel.text = title;

    NSString *sysImg = [specifier propertyForKey:@"systemImage"];
    _iconView.image = sysImg.length ? [UIImage systemImageNamed:sysImg] : nil;

    _slider.minimumValue = (float)_minValue;
    _slider.maximumValue = (float)_maxValue;

    double val = _defaultValue;
    if (_hasKey) {
        id stored = LQCReadPrefValue(_domain, _prefKey);
        if ([stored respondsToSelector:@selector(doubleValue)]) val = [stored doubleValue];
    }
    if (val < _minValue) val = _minValue;
    if (val > _maxValue) val = _maxValue;
    _slider.value = (float)val;
    [self updateValueLabel:val];
}

- (void)updateValueLabel:(double)val {
    NSString *fmt = [NSString stringWithFormat:@"%%.%ldf%%@", (long)MAX(_decimals, 0)];
    _valueLabel.text = [NSString stringWithFormat:fmt, val, _suffix ?: @""];
}

- (void)sliderChanged:(UISlider *)sender {
    double v = (double)sender.value;
    if (_decimals == 0) v = round(v);
    else if (_decimals == 1) v = round(v * 10.0) / 10.0;
    else v = round(v * 100.0) / 100.0;
    [self updateValueLabel:v];
    if (!_hasKey) return;
    CFTimeInterval now = CACurrentMediaTime();
    if (now - _lastPostTime >= 0.08) {
        _lastPostTime = now;
        LQCWritePrefValue(_domain, _prefKey, @(v));
        LQCPostPrefsChanged();
    }
}

- (void)sliderFinished:(UISlider *)sender {
    double v = (double)sender.value;
    if (_decimals == 0) v = round(v);
    else if (_decimals == 1) v = round(v * 10.0) / 10.0;
    else v = round(v * 100.0) / 100.0;
    sender.value = (float)v;
    [self updateValueLabel:v];
    if (!_hasKey) return;
    LQCWritePrefValue(_domain, _prefKey, @(v));
    LQCPostPrefsChanged();
}

@end
