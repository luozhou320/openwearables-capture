import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Persisted app display language. English remains the compatibility default.
class AppLocaleSettings {
  static const String _languageCodeKey = 'app_display_language_code';
  static const Locale english = Locale('en');
  static const Locale chinese = Locale('zh');
  static const List<Locale> supportedLocales = [english, chinese];

  static final ValueNotifier<Locale> _localeNotifier =
      ValueNotifier<Locale>(english);

  static ValueListenable<Locale> get localeListenable => _localeNotifier;
  static Locale get currentLocale => _localeNotifier.value;

  static Future<void> initialize() async {
    final preferences = await SharedPreferences.getInstance();
    final code = preferences.getString(_languageCodeKey);
    _localeNotifier.value = code == chinese.languageCode ? chinese : english;
  }

  /// Updates the visible UI immediately, then persists the selection.
  static Future<void> setLocale(Locale locale) async {
    final normalized =
        locale.languageCode == chinese.languageCode ? chinese : english;
    _localeNotifier.value = normalized;
    final preferences = await SharedPreferences.getInstance();
    await preferences.setString(
      _languageCodeKey,
      normalized.languageCode,
    );
  }
}
