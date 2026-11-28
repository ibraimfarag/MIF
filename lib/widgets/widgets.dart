/// The shared widget library: one import brings a screen every primitive and
/// token it is allowed to use.
///
/// A screen imports tokens (`core/theme/tokens.dart`) and this file, and nothing
/// else from `widgets/`. The point of the barrel is that a new primitive lands
/// in one place and every screen sees it; a screen that reaches into a single
/// `widgets/app_*.dart` is the first sign the two have drifted.
library;

export 'app_action.dart';
export 'app_badge.dart';
export 'app_button.dart';
export 'app_card.dart';
export 'app_dialog.dart';
export 'app_field.dart';
export 'app_hero_aura.dart';
export 'app_kv.dart';
export 'app_layer_card.dart';
export 'app_layer_depth.dart';
export 'app_layer_marks.dart';
export 'app_layer_orbit.dart';
export 'app_layer_satellite.dart';
export 'app_layer_strata.dart';
export 'app_page.dart';
export 'app_posture_block.dart';
export 'app_score.dart';
export 'app_stat.dart';
export 'app_state.dart';
export 'app_table.dart';
export 'app_text.dart';
export 'app_toolbar.dart';
