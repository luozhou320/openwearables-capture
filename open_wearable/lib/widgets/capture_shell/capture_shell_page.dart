import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:open_wearable/l10n/app_l10n.dart';
import 'package:open_wearable/theme/app_theme.dart';
import 'package:open_wearable/view_models/sensor_recorder_provider_facade.dart';
import 'package:open_wearable/view_models/wearables_provider.dart';
import 'package:open_wearable/widgets/capture_shell/capture_home_page.dart';
import 'package:open_wearable/widgets/capture_shell/live_data_page.dart';
import 'package:open_wearable/widgets/capture_shell/recordings_page.dart';
import 'package:open_wearable/widgets/devices/capture_device_pages.dart';
import 'package:open_wearable/widgets/settings/settings_page.dart';
import 'package:provider/provider.dart';

/// Cross-route requests to focus a shell tab (e.g. the Sensors page jumping
/// to Live Data after applying profiles). The shell consumes and clears it.
final ValueNotifier<int?> captureShellTabRequest = ValueNotifier<int?>(null);

/// Dark-instrument shell: four destinations in a floating capsule plus a
/// persistent device-connection action, following the DJI Mimo layout where
/// connection is a first-class citizen outside the tab bar.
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
        onConnect: _showConnectSheet,
      ),
    );
  }

  void _showConnectSheet() {
    final recorder = context.read<SensorRecorderProvider>();
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: false,
      backgroundColor: Theme.of(context).colorScheme.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (sheetContext) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(
                child: Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: Theme.of(context).colorScheme.outlineVariant,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Text(
                sheetContext.tr('Manage devices'),
                style: Theme.of(sheetContext).textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
              ),
              const SizedBox(height: 16),
              _SheetEntry(
                icon: Icons.headphones_outlined,
                title: 'OpenEarable',
                subtitle: 'Connect left and right earbuds',
                onTap: () {
                  Navigator.of(sheetContext).pop();
                  context.push('/connect-devices');
                },
              ),
              if (recorder.elastechBleInput case final belt?)
                ListenableBuilder(
                  listenable: belt,
                  builder: (context, _) => _SheetEntry(
                    icon: Icons.air,
                    title: 'ElasTech',
                    subtitle: belt.connected ? 'Connected' : 'Not connected',
                    onTap: () {
                      Navigator.of(sheetContext).pop();
                      context.push(elastechDevicePath);
                    },
                  ),
                ),
              ListenableBuilder(
                listenable: recorder.polarSdk,
                builder: (context, _) => _SheetEntry(
                  icon: Icons.monitor_heart_outlined,
                  title: 'Polar H10',
                  subtitle: recorder.polarSdk.connected
                      ? 'Connected'
                      : 'Not connected',
                  onTap: () {
                    Navigator.of(sheetContext).pop();
                    context.push(polarH10DevicePath);
                  },
                ),
              ),
              const Divider(height: 24),
              _SheetEntry(
                icon: Icons.tune_rounded,
                title: 'Sensor configuration & recorder',
                subtitle: 'Sensor profiles and the advanced recorder',
                onTap: () {
                  Navigator.of(sheetContext).pop();
                  context.push('/sensors');
                },
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SheetEntry extends StatelessWidget {
  const _SheetEntry({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: Icon(icon),
      title: Text(
        context.tr(title),
        style: Theme.of(context).textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w700,
            ),
      ),
      subtitle: Text(context.tr(subtitle)),
      trailing: const Icon(Icons.chevron_right),
      onTap: onTap,
    );
  }
}

class _InstrumentNavBar extends StatelessWidget {
  const _InstrumentNavBar({
    required this.index,
    required this.onSelected,
    required this.onConnect,
  });

  final int index;
  final ValueChanged<int> onSelected;
  final VoidCallback onConnect;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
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
            const SizedBox(width: 12),
            _ConnectButton(
              key: const Key('capture-shell-connect'),
              onTap: onConnect,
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

/// Persistent connection action with an aggregate status dot: grey when no
/// input is available, green when at least one input is live.
class _ConnectButton extends StatelessWidget {
  const _ConnectButton({super.key, required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final recorder = context.watch<SensorRecorderProvider>();
    final wearables = context.watch<WearablesProvider>();
    final anyInput = wearables.wearables.isNotEmpty ||
        recorder.elastechBleInput?.connected == true ||
        recorder.polarSdk.connected ||
        recorder.isAudioInputEnabled;
    return Semantics(
      button: true,
      label: context.tr('Manage devices'),
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: onTap,
        child: Container(
          width: 64,
          height: 64,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: colors.surface,
            border: Border.all(color: colors.outlineVariant),
          ),
          child: Stack(
            alignment: Alignment.center,
            children: [
              Icon(Icons.link_rounded, color: colors.onSurface),
              Positioned(
                right: 14,
                top: 14,
                child: Container(
                  width: 10,
                  height: 10,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: anyInput
                        ? AppTheme.instrumentReady
                        : colors.onSurfaceVariant,
                    border: Border.all(
                      color: colors.surface,
                      width: 1.5,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
