import 'package:flutter/material.dart';
import 'package:flutter_platform_widgets/flutter_platform_widgets.dart';
import 'package:go_router/go_router.dart';
import 'package:open_wearable/l10n/app_l10n.dart';
import 'package:open_wearable/view_models/wearables_provider.dart';
import 'package:open_wearable/widgets/capture_shell/capture_shell_page.dart';
import 'package:open_wearable/widgets/common/no_devices_prompt.dart';
import 'package:open_wearable/widgets/connector_activity_indicator.dart';
import 'package:open_wearable/widgets/recording_activity_indicator.dart';
import 'package:open_wearable/widgets/sensors/configuration/sensor_configuration_view.dart';
import 'package:open_wearable/widgets/sensors/local_recorder/local_recorder_view.dart';
import 'package:provider/provider.dart';

class SensorPageController {
  _SensorPageState? _state;
  int? _pendingTabIndex;

  void _attach(_SensorPageState state) {
    _state = state;
    if (_pendingTabIndex != null) {
      state.openTab(_pendingTabIndex!);
      _pendingTabIndex = null;
    }
  }

  void _detach(_SensorPageState state) {
    if (_state == state) {
      _state = null;
    }
  }

  void openTab(int tabIndex) {
    final attachedState = _state;
    if (attachedState == null) {
      _pendingTabIndex = tabIndex;
      return;
    }
    attachedState.openTab(tabIndex);
  }
}

/// Sensor configuration and the advanced recorder. The live graphs moved to
/// the shell's Live Data dock tab; applying profiles jumps there.
class SensorPage extends StatefulWidget {
  final SensorPageController? controller;

  const SensorPage({
    super.key,
    this.controller,
  });

  @override
  State<SensorPage> createState() => _SensorPageState();
}

class _SensorPageState extends State<SensorPage>
    with SingleTickerProviderStateMixin {
  late final TabController _tabController;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 2, vsync: this);
    widget.controller?._attach(this);
  }

  @override
  void didUpdateWidget(covariant SensorPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller?._detach(this);
      widget.controller?._attach(this);
    }
  }

  @override
  void dispose() {
    widget.controller?._detach(this);
    _tabController.dispose();
    super.dispose();
  }

  void openTab(int tabIndex) {
    final safeIndex = tabIndex.clamp(0, _tabController.length - 1).toInt();
    if (_tabController.index == safeIndex) return;
    _tabController.animateTo(safeIndex);
  }

  void _openShellLiveData() {
    captureShellTabRequest.value = 1;
    if (context.canPop()) {
      context.pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Consumer<WearablesProvider>(
      builder: (context, wearablesProvider, child) {
        final hasConnectedDevices = wearablesProvider.wearables.isNotEmpty;
        final noDevicesPrompt = ListView(
          children: [
            NoDevicesPrompt(
              onScanPressed: () => context.push('/connect-devices'),
            ),
          ],
        );

        return PlatformScaffold(
          body: NestedScrollView(
            headerSliverBuilder:
                (BuildContext context, bool innerBoxIsScrolled) {
              return [
                SliverAppBar(
                  title: PlatformText(context.tr('Sensors')),
                  actions: [
                    const AppBarRecordingIndicator(),
                    const ConnectorActivityIndicator(),
                    PlatformIconButton(
                      icon: Icon(context.platformIcons.bluetooth),
                      onPressed: () {
                        context.push('/connect-devices');
                      },
                    ),
                  ],
                  pinned: true,
                  floating: false,
                  snap: false,
                  forceElevated: innerBoxIsScrolled,
                  bottom: TabBar(
                    controller: _tabController,
                    tabs: [
                      Tab(text: context.tr('Configure')),
                      Tab(
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const RecordingActivityIndicator(size: 14),
                              const SizedBox(width: 4),
                              PlatformText(context.tr('Recorder')),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ];
            },
            body: TabBarView(
              controller: _tabController,
              children: [
                hasConnectedDevices
                    ? SensorConfigurationView(
                        onSetConfigPressed: _openShellLiveData,
                      )
                    : noDevicesPrompt,
                const LocalRecorderView(),
              ],
            ),
          ),
        );
      },
    );
  }
}
