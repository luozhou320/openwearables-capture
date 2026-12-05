import 'package:flutter/material.dart';
import 'package:flutter_platform_widgets/flutter_platform_widgets.dart';
import 'package:open_wearable/l10n/app_l10n.dart';

class LocalRecorderDialogs {
  static Future<bool> askOverwriteConfirmation(
    BuildContext context,
    String dirPath,
  ) async {
    return await showPlatformDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: PlatformText(ctx.tr('Directory not empty')),
            content: PlatformText(
              ctx.trFormat(
                '"{dir}" already contains files or folders.\n\nNew sensor files will be added; existing files with the same names will be overwritten. Continue anyway?',
                {'dir': dirPath},
              ),
            ),
            actions: [
              PlatformTextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: PlatformText(ctx.tr('Cancel')),
              ),
              PlatformTextButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: PlatformText(ctx.tr('Continue')),
              ),
            ],
          ),
        ) ??
        false;
  }

  static Future<void> showErrorDialog(
    BuildContext context,
    String message,
  ) async {
    await showPlatformDialog(
      context: context,
      builder: (dialogContext) => PlatformAlertDialog(
        title: PlatformText(dialogContext.tr('Error')),
        content: PlatformText(message),
        actions: [
          PlatformDialogAction(
            child: PlatformText(dialogContext.tr('OK')),
            onPressed: () => Navigator.pop(dialogContext),
          ),
        ],
      ),
    );
  }
}
