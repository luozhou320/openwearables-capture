import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:open_wearable/l10n/app_l10n.dart';
import 'package:open_wearable/theme/app_theme.dart';
import 'package:open_wearable/view_models/sensor_recorder_provider_facade.dart';
import 'package:open_wearable/widgets/capture_shell/capture_home_page.dart';
import 'package:open_wearable/widgets/capture_shell/live_data_page.dart';
import 'package:open_wearable/widgets/capture_shell/recordings_page.dart';
import 'package:open_wearable/widgets/sensors/local_recorder/recording_session_screen.dart';
import 'package:open_wearable/widgets/settings/settings_page.dart';
import 'package:provider/provider.dart';

/// Cross-route requests to focus a shell tab (e.g. the Sensors page jumping
/// to Live Data after applying profiles). The shell consumes and clears it.
final ValueNotifier<int?> captureShellTabRequest = ValueNotifier<int?>(null);

/// Dark-instrument shell: four destinations in a floating capsule. The
/// trailing slot stays empty while idle — device connection lives on the
/// Capture wall tiles — and surfaces a pulsing recording-return button only
/// while a minimized session is live.
class CaptureShellPage extends StatefulWidget {
  const CaptureShellPage({super.key, this.initialIndex = 0});

  final int initialIndex;

  @override
  State<CaptureShellPage> createState() => _CaptureShellPageState();
}

class _CaptureShellPageState extends State<CaptureShellPage> {
  static const int _dataTabIndex = 2;

  late int _index = widget.initialIndex.clamp(0, 3);
  final ValueNotifier<int> _dataRefreshSignal = ValueNotifier<int>(0);

  @override
  void initState() {
    super.initState();
    captureShellTabRequest.addListener(_onTabRequest);
  }

  @override
  void dispose() {
    captureShellTabRequest.removeListener(_onTabRequest);
    _dataRefreshSignal.dispose();
    super.dispose();
  }

  void _onTabRequest() {
    final requested = captureShellTabRequest.value;
    if (requested == null || !mounted) return;
    captureShellTabRequest.value = null;
    _selectSection(requested.clamp(0, 3));
  }

  void _selectSection(int value) {
    setState(() => _index = value);
    if (value == _dataTabIndex) _dataRefreshSignal.value++;
  }

  @override
  Widget build(BuildContext context) {
    final sections = [
      const CaptureHomePage(),
      const LiveDataPage(),
      RecordingsPage(refreshSignal: _dataRefreshSignal),
      SettingsPage(
        onLogsRequested: () => context.push('/log-files'),
        onConnectRequested: () => context.push('/connect-devices'),
        onGeneralSettingsRequested: () => context.push('/settings/general'),
        onConnectorsRequested: () => context.push('/settings/connectors'),
      ),
    ];
    return Scaffold(
      body: IndexedStack(index: _index, children: sections),
      bottomNavigationBar: _InstrumentNavBar(
        index: _index,
        onSelected: _selectSection,
      ),
    );
  }
}

class _InstrumentNavBar extends StatelessWidget {
  const _InstrumentNavBar({
    required this.index,
    required this.onSelected,
  });

  final int index;
  final ValueChanged<int> onSelected;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final recorder = context.watch<SensorRecorderProvider>();
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 6, 16, 12),
        child: Row(
          children: [
            Expanded(
              child: Container(
                height: 64,
                decoration: BoxDecoration(
                  color: colors.surface,
                  borderRadius: BorderRadius.circular(32),
                  border: Border.all(color: colors.outlineVariant),
                ),
                child: Row(
                  children: [
                    _NavItem(
                      key: const Key('capture-shell-tab-capture'),
                      icon: Icons.fiber_manual_record_outlined,
                      selectedIcon: Icons.fiber_manual_record,
                      label: context.tr('Capture'),
                      selected: index == 0,
                      onTap: () => onSelected(0),
                    ),
                    _NavItem(
                      key: const Key('capture-shell-tab-livedata'),
                      icon: Icons.show_chart_rounded,
                      selectedIcon: Icons.show_chart_rounded,
                      label: context.tr('Live Data'),
                      selected: index == 1,
                      onTap: () => onSelected(1),
                    ),
                    _NavItem(
                      key: const Key('capture-shell-tab-data'),
                      icon: Icons.folder_outlined,
                      selectedIcon: Icons.folder,
                      label: context.tr('Data'),
                      selected: index == 2,
                      onTap: () => onSelected(2),
                    ),
                    _NavItem(
                      key: const Key('capture-shell-tab-settings'),
                      icon: Icons.settings_outlined,
                      selectedIcon: Icons.settings,
                      label: context.tr('Settings'),
                      selected: index == 3,
                      onTap: () => onSelected(3),
                    ),
                  ],
                ),
              ),
            ),
            AnimatedSwitcher(
              duration: MediaQuery.disableAnimationsOf(context)
                  ? Duration.zero
                  : const Duration(milliseconds: 220),
              transitionBuilder: (child, animation) => ScaleTransition(
                scale: CurvedAnimation(
                  parent: animation,
                  curve: Curves.easeOutBack,
                ),
                child: FadeTransition(opacity: animation, child: child),
              ),
              child: recorder.isRecording
                  ? Padding(
                      key: const ValueKey('recording-return-slot'),
                      padding: const EdgeInsets.only(left: 12),
                      child: _RecordingReturnButton(
                        key: const Key('capture-shell-recording-return'),
                        onTap: () =>
                            resumeRecordingCockpit(context, recorder),
                      ),
                    )
                  : const SizedBox.shrink(
                      key: ValueKey('recording-return-empty'),
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

class _NavItem extends StatelessWidget {
  const _NavItem({
    super.key,
    required this.icon,
    required this.selectedIcon,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final IconData icon;
  final IconData selectedIcon;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Expanded(
      child: Semantics(
        button: true,
        selected: selected,
        label: label,
        child: InkWell(
          borderRadius: BorderRadius.circular(32),
          onTap: onTap,
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Container(
                width: 40,
                height: 28,
                decoration: BoxDecoration(
                  color: selected
                      ? colors.onSurface.withValues(alpha: 0.14)
                      : Colors.transparent,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Icon(
                  selected ? selectedIcon : icon,
                  size: 20,
                  color: selected ? colors.onSurface : colors.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                label,
                style: Theme.of(context).textTheme.labelSmall?.copyWith(
                      color: selected
                          ? colors.onSurface
                          : colors.onSurfaceVariant,
                      fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                    ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Dock action shown only while a session is recording: a red pulsing
/// button that genie-restores the minimized cockpit. Device connection is
/// handled by the Capture wall tiles, so this slot stays empty when idle.
class _RecordingReturnButton extends StatefulWidget {
  const _RecordingReturnButton({super.key, required this.onTap});

  final VoidCallback onTap;

  @override
  State<_RecordingReturnButton> createState() =>
      _RecordingReturnButtonState();
}

class _RecordingReturnButtonState extends State<_RecordingReturnButton>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulse = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1300),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _pulse.stop();
      _pulse.value = 0;
    } else if (!_pulse.isAnimating) {
      _pulse.repeat(reverse: true);
    }
  }

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    const accent = AppTheme.instrumentRecord;
    return Semantics(
      button: true,
      label: context.tr('Return to recording cockpit'),
      child: GestureDetector(
        onTap: widget.onTap,
        child: AnimatedBuilder(
          animation: _pulse,
          builder: (context, child) => Container(
            width: 64,
            height: 64,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  Color.lerp(accent, Colors.white, 0.22)!,
                  Color.lerp(accent, Colors.black, 0.12)!,
                ],
              ),
              boxShadow: [
                BoxShadow(
                  color: accent.withValues(
                    alpha: 0.30 + 0.22 * _pulse.value,
                  ),
                  blurRadius: 14 + 10 * _pulse.value,
                  spreadRadius: -1,
                ),
              ],
            ),
            child: child,
          ),
          child: const Icon(
            Icons.open_in_full_rounded,
            color: Colors.white,
            size: 26,
          ),
        ),
      ),
    );
  }
}
