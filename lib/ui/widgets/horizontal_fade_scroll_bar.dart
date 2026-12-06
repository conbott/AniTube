import 'package:flutter/material.dart';

/// Wraps a horizontally scrollable strip and overlays subtle edge-fade gradients
/// with directional chevrons whenever off-screen items exist to the left or right.
///
/// Uses an [IgnorePointer] [Stack] with [LinearGradient] rather than [ShaderMask]
/// to avoid offscreen `saveLayer` overhead on mobile GPUs.
class HorizontalFadeScrollBar extends StatefulWidget {
  final ScrollController? controller;
  final Widget? child;
  final Widget Function(BuildContext context, ScrollController controller)? builder;
  final Color? fadeColor;
  final double fadeWidth;
  final double chevronSize;

  const HorizontalFadeScrollBar({
    super.key,
    this.controller,
    this.child,
    this.builder,
    this.fadeColor,
    this.fadeWidth = 28.0,
    this.chevronSize = 16.0,
  }) : assert(child != null || builder != null, 'Provide either child or builder');

  @override
  State<HorizontalFadeScrollBar> createState() => _HorizontalFadeScrollBarState();
}

class _HorizontalFadeScrollBarState extends State<HorizontalFadeScrollBar> {
  ScrollController? _ownedController;
  bool _canScrollLeft = false;
  bool _canScrollRight = false;
  double? _lastMaxWidth;
  bool _postFrameScheduled = false;

  ScrollController get _effectiveController =>
      widget.controller ?? (_ownedController ??= ScrollController());

  @override
  void initState() {
    super.initState();
    _effectiveController.addListener(_onControllerChanged);
    _scheduleRecompute();
  }

  @override
  void didUpdateWidget(covariant HorizontalFadeScrollBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller?.removeListener(_onControllerChanged);
      if (oldWidget.controller == null && widget.controller != null) {
        _ownedController?.removeListener(_onControllerChanged);
        _ownedController?.dispose();
        _ownedController = null;
      }
      _effectiveController.addListener(_onControllerChanged);
    }
    _scheduleRecompute();
  }

  @override
  void dispose() {
    widget.controller?.removeListener(_onControllerChanged);
    _ownedController?.removeListener(_onControllerChanged);
    _ownedController?.dispose();
    super.dispose();
  }

  void _onControllerChanged() {
    if (!mounted) return;
    final ctrl = _effectiveController;
    if (!ctrl.hasClients) return;
    _updateFromMetrics(ctrl.position);
  }

  void _scheduleRecompute() {
    if (_postFrameScheduled) return;
    _postFrameScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _postFrameScheduled = false;
      if (!mounted) return;
      final ctrl = _effectiveController;
      if (ctrl.hasClients) {
        _updateFromMetrics(ctrl.position);
      }
    });
  }

  void _updateFromMetrics(ScrollMetrics metrics) {
    if (metrics.axis != Axis.horizontal) return;
    final maxExtent = metrics.maxScrollExtent;
    final nextLeft = maxExtent > 2.0 && metrics.pixels > 2.0;
    final nextRight = maxExtent > 2.0 && metrics.pixels < maxExtent - 2.0;
    if (nextLeft != _canScrollLeft || nextRight != _canScrollRight) {
      if (mounted) {
        setState(() {
          _canScrollLeft = nextLeft;
          _canScrollRight = nextRight;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final bgColor = widget.fadeColor ?? Theme.of(context).scaffoldBackgroundColor;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final chevronColor = (isDark ? Colors.white : Colors.black).withValues(alpha: 0.78);

    return LayoutBuilder(
      builder: (context, constraints) {
        if (_lastMaxWidth != constraints.maxWidth) {
          _lastMaxWidth = constraints.maxWidth;
          _scheduleRecompute();
        }
        final content = widget.builder != null
            ? widget.builder!(context, _effectiveController)
            : widget.child!;

        return Stack(
          alignment: Alignment.center,
          children: [
            NotificationListener<ScrollMetricsNotification>(
              onNotification: (notification) {
                if (notification.metrics.axis == Axis.horizontal) {
                  _updateFromMetrics(notification.metrics);
                }
                return false;
              },
              child: NotificationListener<ScrollNotification>(
                onNotification: (notification) {
                  if (notification.metrics.axis == Axis.horizontal) {
                    _updateFromMetrics(notification.metrics);
                  }
                  return false;
                },
                child: content,
              ),
            ),
            if (_canScrollLeft)
              Positioned(
                left: 0,
                top: 0,
                bottom: 0,
                width: widget.fadeWidth,
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.centerLeft,
                        end: Alignment.centerRight,
                        colors: [
                          bgColor,
                          bgColor.withValues(alpha: 0.85),
                          bgColor.withValues(alpha: 0.0),
                        ],
                        stops: const [0.0, 0.42, 1.0],
                      ),
                    ),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Padding(
                        padding: const EdgeInsets.only(left: 2),
                        child: Icon(
                          Icons.chevron_left_rounded,
                          size: widget.chevronSize,
                          color: chevronColor,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            if (_canScrollRight)
              Positioned(
                right: 0,
                top: 0,
                bottom: 0,
                width: widget.fadeWidth,
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.centerRight,
                        end: Alignment.centerLeft,
                        colors: [
                          bgColor,
                          bgColor.withValues(alpha: 0.85),
                          bgColor.withValues(alpha: 0.0),
                        ],
                        stops: const [0.0, 0.42, 1.0],
                      ),
                    ),
                    child: Align(
                      alignment: Alignment.centerRight,
                      child: Padding(
                        padding: const EdgeInsets.only(right: 2),
                        child: Icon(
                          Icons.chevron_right_rounded,
                          size: widget.chevronSize,
                          color: chevronColor,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}
