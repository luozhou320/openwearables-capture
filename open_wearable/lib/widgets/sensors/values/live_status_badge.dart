import 'package:flutter/material.dart';
import 'package:open_wearable/l10n/app_l10n.dart';

/// Active receipt uses a breathing light; other states keep icon and text.
class LiveStatusBadge extends StatefulWidget {
  const LiveStatusBadge({
    super.key,
    required this.deviceName,
    required this.status,
    required this.receiving,
  });

  final String deviceName;
  final String status;
  final bool receiving;

  @override
  State<LiveStatusBadge> createState() => _LiveStatusBadgeState();
}

class _LiveStatusBadgeState extends State<LiveStatusBadge>
    with SingleTickerProviderStateMixin {
  late final AnimationController _breath;
  var _disableAnimations = false;

  @override
  void initState() {
    super.initState();
    _breath = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1400),
      value: 0.5,
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _disableAnimations = MediaQuery.disableAnimationsOf(context);
    _syncAnimation();
  }

  @override
  void didUpdateWidget(covariant LiveStatusBadge oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncAnimation();
  }

  void _syncAnimation() {
    final animate = widget.receiving && !_disableAnimations;
    if (animate) {
      if (!_breath.isAnimating) _breath.repeat(reverse: true);
    } else {
      _breath.stop();
      _breath.value = 0.5;
    }
  }

  @override
  void dispose() {
    _breath.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final hasError = widget.status.startsWith('No recent') ||
        widget.status == 'Check strap contact';
    final foreground = widget.receiving
        ? (dark ? const Color(0xFFA5D6A7) : const Color(0xFF2E7D32))
        : hasError
            ? colors.error
            : colors.onSurfaceVariant;
    final translatedStatus = context.tr(widget.status);
    final semantics = Semantics(
      label: context.trFormat(
        '{device} status: {status}',
        {'device': widget.deviceName, 'status': translatedStatus},
      ),
      liveRegion: true,
      excludeSemantics: true,
      child: widget.receiving
          ? Tooltip(
              message: '${widget.deviceName}: $translatedStatus',
              child: SizedBox(
                width: 32,
                height: 32,
                child: Center(
                  child: AnimatedBuilder(
                    animation: _breath,
                    builder: (context, _) {
                      final pulse = Curves.easeInOut.transform(_breath.value);
                      return Container(
                        key: const Key('live-status-breathing-light'),
                        width: 12,
                        height: 12,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: foreground.withValues(
                            alpha: 0.5 + pulse * 0.5,
                          ),
                          boxShadow: [
                            BoxShadow(
                              color: foreground.withValues(
                                alpha: 0.2 + pulse * 0.35,
                              ),
                              blurRadius: 5 + pulse * 5,
                              spreadRadius: pulse * 2,
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                ),
              ),
            )
          : _TextStatusBadge(
              status: widget.status,
              foreground: foreground,
              hasError: hasError,
              dark: dark,
            ),
    );
    return semantics;
  }
}

class _TextStatusBadge extends StatelessWidget {
  const _TextStatusBadge({
    required this.status,
    required this.foreground,
    required this.hasError,
    required this.dark,
  });

  final String status;
  final Color foreground;
  final bool hasError;
  final bool dark;

  @override
  Widget build(BuildContext context) {
    final background = foreground.withValues(alpha: dark ? 0.16 : 0.10);
    final icon = hasError
        ? Icons.error_outline
        : status == 'Disconnected' || status == 'Reconnecting…'
            ? Icons.bluetooth_disabled_outlined
            : Icons.hourglass_top_outlined;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(20),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 16, color: foreground),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                context.tr(status),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.labelMedium?.copyWith(
                      color: foreground,
                      fontWeight: FontWeight.w700,
                    ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
