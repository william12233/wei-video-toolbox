/// Shared layout constants (concentric corners, spacing, sizes).
/// Leaf module: imports nothing from the app.
///
/// Concentric corner rule (same as WMP): the inner radius equals
/// the outer radius minus the uniform inset between them, so
/// nested rounded rectangles stay parallel on every side:
/// card 14 - inset 6 = inner control 8; dialog 18 - inset 8 = 10.
library;

const double cardRadius = 14;
const double cardInset = 6;
const double innerRadius = cardRadius - cardInset; // 8
const double dialogRadius = 18;
const double dialogInset = 8;
const double dialogInnerRadius = dialogRadius - dialogInset; // 10
const double controlRadius = 9;
const double chipRadius = 6;
const double thumbRadius = 10;

/// Spacing scale (multiples of 4, same rhythm as WMP).
const double space4 = 4;
const double space8 = 8;
const double space12 = 12;
const double space14 = 14;
const double space20 = 20;

/// Compact control sizes: small and delicate, never oversized.
const double navWidth = 188;
const double navRowHeight = 38;
const double listRowHeight = 44;
const double iconButtonSize = 32;
const double queuePanelHeight = 136;
