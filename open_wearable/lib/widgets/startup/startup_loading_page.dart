import 'package:flutter/material.dart';

class StartupLoadingPage extends StatefulWidget {
  const StartupLoadingPage({super.key, this.onReady});

  final VoidCallback? onReady;

  @override
  State<StartupLoadingPage> createState() => _StartupLoadingPageState();
}

class _StartupLoadingPageState extends State<StartupLoadingPage> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) {
        return;
      }
      widget.onReady?.call();
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF0B0E11),
      body: Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 48),
          child: Image.asset(
            'assets/branding/asthlete_lockup_dark.png',
            width: 220,
            fit: BoxFit.contain,
            semanticLabel: 'Asthlete',
          ),
        ),
      ),
    );
  }
}
