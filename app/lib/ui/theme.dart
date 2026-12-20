// Same visual language as TGVault: near-black, one sage accent, amber = waiting,
// brick = failed, hairlines instead of shadows, IBM Plex Sans + Mono.

import 'package:material_ui/material_ui.dart';

class C {
  static const bg = Color(0xFF0F1012);
  static const surface = Color(0xFF17191C);
  static const raised = Color(0xFF1E2125);
  static const line = Color(0xFF2A2E33);
  static const lineStrong = Color(0xFF3A3F45);
  static const text = Color(0xFFE4E2DD);
  static const text2 = Color(0xFFB7BAC0);
  static const muted = Color(0xFF8E939A);
  static const faint = Color(0xFF6F747B);
  static const accent = Color(0xFF7FB3A0);
  static const warn = Color(0xFFD4A24C);
  static const err = Color(0xFFCF6B5A);
  static const errSoft = Color(0xFFE08A7A);
}

const sans = 'IBMPlexSans';
const mono = 'IBMPlexMono';

class T {
  static const body = TextStyle(fontFamily: sans, fontSize: 15, height: 1.45, color: C.text);
  static const small = TextStyle(fontFamily: sans, fontSize: 13, height: 1.4, color: C.muted);
  static const strong = TextStyle(fontFamily: sans, fontSize: 16, height: 1.3, fontWeight: FontWeight.w600, color: C.text);
  static const h1 = TextStyle(fontFamily: sans, fontSize: 22, height: 1.25, fontWeight: FontWeight.w600, color: C.text);
  static const h2 = TextStyle(fontFamily: sans, fontSize: 16, fontWeight: FontWeight.w600, color: C.text);
  static const label = TextStyle(
      fontFamily: sans, fontSize: 12, fontWeight: FontWeight.w500, letterSpacing: 0.9, color: C.muted);
  static const mono13 = TextStyle(fontFamily: mono, fontSize: 13, height: 1.45, color: C.text);
  static const mono12 = TextStyle(fontFamily: mono, fontSize: 12.5, height: 1.7, color: C.text2);
}

/// A hand over anything you can click. Desktop apps get a plain arrow otherwise.
const hand = WidgetStateMouseCursor.clickable;

ThemeData buildTheme() {
  const scheme = ColorScheme.dark(
    surface: C.surface,
    primary: C.accent,
    onPrimary: C.bg,
    secondary: C.accent,
    error: C.err,
    onSurface: C.text,
    outline: C.line,
  );
  final border = OutlineInputBorder(
    borderRadius: BorderRadius.circular(8),
    borderSide: const BorderSide(color: C.lineStrong),
  );
  return ThemeData(
    useMaterial3: true,
    brightness: Brightness.dark,
    colorScheme: scheme,
    scaffoldBackgroundColor: C.bg,
    fontFamily: sans,
    textTheme: const TextTheme(bodyMedium: T.body, bodyLarge: T.body, bodySmall: T.small),
    splashFactory: NoSplash.splashFactory,
    highlightColor: Colors.transparent,
    hoverColor: const Color(0x0DFFFFFF),
    dividerColor: C.line,
    appBarTheme: const AppBarTheme(
        backgroundColor: C.bg, surfaceTintColor: Colors.transparent, elevation: 0, titleTextStyle: T.h1, centerTitle: false),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: C.surface,
      indicatorColor: C.raised,
      labelTextStyle: WidgetStateProperty.resolveWith(
          (s) => T.small.copyWith(color: s.contains(WidgetState.selected) ? C.text : C.muted)),
      iconTheme: WidgetStateProperty.resolveWith(
          (s) => IconThemeData(color: s.contains(WidgetState.selected) ? C.accent : C.muted)),
    ),
    snackBarTheme: const SnackBarThemeData(backgroundColor: C.raised, contentTextStyle: T.body, behavior: SnackBarBehavior.floating),
    bottomSheetTheme: const BottomSheetThemeData(backgroundColor: C.surface, surfaceTintColor: Colors.transparent),
    textButtonTheme: const TextButtonThemeData(style: ButtonStyle(mouseCursor: hand)),
    iconButtonTheme: const IconButtonThemeData(style: ButtonStyle(mouseCursor: hand)),
    segmentedButtonTheme: const SegmentedButtonThemeData(style: ButtonStyle(mouseCursor: hand)),
    listTileTheme: const ListTileThemeData(mouseCursor: hand),
    filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
            enabledMouseCursor: SystemMouseCursors.click,
            disabledMouseCursor: SystemMouseCursors.basic,
            minimumSize: const Size(48, 48), textStyle: T.body, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)))),
    outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
            enabledMouseCursor: SystemMouseCursors.click,
            disabledMouseCursor: SystemMouseCursors.basic,
            foregroundColor: C.text,
            side: const BorderSide(color: C.lineStrong),
            minimumSize: const Size(48, 48),
            textStyle: T.body,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)))),
    dividerTheme: const DividerThemeData(color: C.line, thickness: 1, space: 1),
    inputDecorationTheme: InputDecorationTheme(
      isDense: true,
      filled: true,
      fillColor: C.raised,
      contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 11),
      border: border,
      enabledBorder: border,
      focusedBorder: border.copyWith(borderSide: const BorderSide(color: C.accent)),
      hintStyle: const TextStyle(color: C.faint),
      labelStyle: T.small,
    ),
    checkboxTheme: CheckboxThemeData(
      side: const BorderSide(color: C.lineStrong, width: 1.2),
      fillColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? C.accent : Colors.transparent),
      checkColor: const WidgetStatePropertyAll(C.bg),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(3)),
    ),
    switchTheme: SwitchThemeData(
      thumbColor: const WidgetStatePropertyAll(C.text),
      trackColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? C.accent : C.lineStrong),
      trackOutlineColor: const WidgetStatePropertyAll(Colors.transparent),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: C.surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10), side: const BorderSide(color: C.line)),
    ),
    tooltipTheme: TooltipThemeData(
      decoration: BoxDecoration(color: C.raised, borderRadius: BorderRadius.circular(8), border: Border.all(color: C.line)),
      textStyle: T.small.copyWith(color: C.text),
    ),
    scrollbarTheme: const ScrollbarThemeData(thumbColor: WidgetStatePropertyAll(C.lineStrong)),
    progressIndicatorTheme: const ProgressIndicatorThemeData(color: C.accent, linearTrackColor: C.line),
    popupMenuTheme: PopupMenuThemeData(
      color: C.raised,
      elevation: 0,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8), side: const BorderSide(color: C.line)),
      textStyle: T.body,
    ),
  );
}
