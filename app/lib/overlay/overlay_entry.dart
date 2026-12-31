/// The overlay engine's app. `main.dart` declares the entry point that
/// flutter_overlay_window starts (it looks the name up in main.dart):
///
/// ```dart
/// @pragma('vm:entry-point')
/// void overlayMain() => runOverlay();
/// ```
library;

import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

import '../theme/theme.dart';
import '../ui/format.dart' show chipLabel;
import '../ui/overlay/overlay_widgets.dart';
import 'overlay_bus.dart';
import 'overlay_protocol.dart';

export 'overlay_bus.dart' show OverlayController, OverlayFrame;

/// Builds the overlay UI for one [OverlayFrame].
typedef OverlayBuilder = Widget Function(BuildContext context, OverlayFrame frame, OverlayController controller);

/// Starts the stateless overlay renderer: it listens for [OverlayFrame]s from
/// the Guard, never opens the database and never receives PCM.
void runOverlay({OverlayBuilder? builder, bool accessibility = false}) {
  WidgetsFlutterBinding.ensureInitialized();
  final controller = OverlayController.start(accessibility: accessibility);
  runApp(_OverlayApp(controller: controller, builder: builder ?? defaultOverlayBuilder));
}

/// The UI agent's widgets (lib/ui/overlay/) wired to the controller.
Widget defaultOverlayBuilder(BuildContext context, OverlayFrame frame, OverlayController controller) {
  final view = frame.view;
  if (frame.otpShield) {
    return OtpShield(onDismiss: controller.dismissOtpShield, replay: view?.replay ?? false);
  }
  if (view == null) return const SizedBox.shrink();
  if (!frame.expanded) {
    // A tip or an answer is readable without opening the card.
    if (frame.caption case final a?) {
      return Align(
        alignment: Alignment.topCenter,
        child: Padding(
          padding: OverlaySurface.pillMargin,
          child: OverlayCaption(
            view: view,
            assist: a,
            onTap: () => controller.setExpanded(true),
            onDismiss: controller.dismissAssist,
          ),
        ),
      );
    }
    return Align(
      alignment: Alignment.topCenter,
      child: Padding(
        padding: OverlaySurface.pillMargin,
        child: OverlayPill(view: view, onTap: () => controller.setExpanded(true)),
      ),
    );
  }
  // The window fits the card (Live check and Quick answer make it taller);
  // past most of the screen the card scrolls inside it.
  return SingleChildScrollView(
    child: _ReportHeight(
      onHeight: controller.fitExpanded,
      child: Padding(
        padding: const EdgeInsets.only(bottom: OverlaySurface.shadowRoom),
        child: OverlayCard(
          view: view,
          stampVerdict: frame.stampVerdict,
          onCollapse: () => controller.setExpanded(false),
          onLiveCheck: () => controller.sendAction(OverlayActions.startLiveCheck, const {}, frame),
          onManualLiveness: (passed) => controller.sendAction(OverlayActions.livenessResult, {'passed': passed}, frame),
          onChip: (chip) => controller.sendAction(OverlayActions.saveChip, {
            'kind': chip.kind.wire,
            'rawText': chip.rawText,
            'label': chipLabel(chip),
            if (chip.tsMs != null) 'tsMs': chip.tsMs,
          }, frame),
          onAskAbout: (personId) => controller.sendAction(OverlayActions.askAboutPerson, {'personId': personId}, frame),
          onSeeCall: (q) =>
              controller.sendAction(OverlayActions.openCall, {'callId': q.callId, 'atMs': q.atMs}, frame),
          onCheckWhatTheySay: frame.voiceOnly
              ? null
              : () => controller.sendAction(OverlayActions.checkWhatTheyAreSaying, const {}, frame),
          helpOffer: frame.helpOffer,
          onHelpEveryCall: () => controller.sendAction(OverlayActions.helpEveryCall, const {}, frame),
          onCallBackTrusted: () => controller.sendAction(OverlayActions.callBackTrusted, const {}, frame),
          quickAnswer: frame.quickAnswer,
          onQuickAnswer: frame.pitchMode ? controller.requestQuickAnswer : null,
          assist: frame.assist,
          changedQuote: frame.changedQuote,
          onAssistSource: (a) => controller.sendAction(OverlayActions.openCall, {'callId': a.callId, 'atMs': a.atMs ?? 0}, frame),
          onResearch: controller.openResearch,
          onAssistDismiss: controller.dismissAssist,
        ),
      ),
    ),
  );
}

/// Calls [onHeight] with its child's laid out height in logical pixels after
/// each frame in which that height changed.
class _ReportHeight extends SingleChildRenderObjectWidget {
  const _ReportHeight({required this.onHeight, super.child});

  final ValueChanged<double> onHeight;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderReportHeight(onHeight);

  @override
  void updateRenderObject(BuildContext context, _RenderReportHeight renderObject) => renderObject.onHeight = onHeight;
}

class _RenderReportHeight extends RenderProxyBox {
  _RenderReportHeight(this.onHeight);

  ValueChanged<double> onHeight;
  double? _reported;

  @override
  void performLayout() {
    super.performLayout();
    final h = size.height;
    if (h == _reported) return;
    _reported = h;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (attached && _reported == h) onHeight(h);
    });
  }
}

class _OverlayApp extends StatelessWidget {
  const _OverlayApp({required this.controller, required this.builder});

  final OverlayController controller;
  final OverlayBuilder builder;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: buildCallSathiTheme(),
      color: Colors.transparent,
      home: Material(
        type: MaterialType.transparency,
        child: ValueListenableBuilder<OverlayFrame>(
          valueListenable: controller.frame,
          builder: (context, frame, _) => builder(context, frame, controller),
        ),
      ),
    );
  }
}
