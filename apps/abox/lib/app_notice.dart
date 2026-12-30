import 'dart:async';

import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:material_ui/material_ui.dart';

bool mobileFeedback(BuildContext context) =>
    switch (Theme.of(context).platform) {
      TargetPlatform.android || TargetPlatform.iOS => true,
      _ => false,
    };

void showAppNotice(
  BuildContext context,
  String text, {
  SnackBarAction? action,
}) {
  if (!context.mounted || text.isEmpty) return;
  if (mobileFeedback(context)) {
    TopNotice().show(context, text, action: action);
  } else {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text), action: action));
  }
}

Future<void> copyWithNotice(
  BuildContext context,
  String text, {
  String success = '已复制',
}) async {
  try {
    await Clipboard.setData(ClipboardData(text: text));
  } catch (_) {
    if (context.mounted) showAppNotice(context, '无法复制，请重试');
    return;
  }
  if (context.mounted) showAppNotice(context, success);
}

/// One transient message per root overlay, including requests from dialogs.
class TopNotice {
  static final _active = Expando<TopNotice>();
  Timer? _timer;
  OverlayEntry? _entry;

  void close() {
    _timer?.cancel();
    _timer = null;
    _entry?.remove();
    _entry?.dispose();
    _entry = null;
  }

  void show(
    BuildContext context,
    String text, {
    SnackBarAction? action,
    IconData? icon,
  }) {
    final overlay = Overlay.maybeOf(context, rootOverlay: true);
    if (overlay == null || !overlay.mounted) return;
    _active[overlay]?.close();
    _active[overlay] = this;
    final entry = OverlayEntry(
      builder: (context) {
        final colors = Theme.of(context).colorScheme;
        return Positioned(
          top: 0,
          left: 0,
          right: 0,
          child: SafeArea(
            bottom: false,
            minimum: const EdgeInsets.symmetric(horizontal: 16),
            child: Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Center(
                child: IgnorePointer(
                  ignoring: action == null,
                  child: Semantics(
                    liveRegion: true,
                    child: Material(
                      key: const ValueKey('top-notice'),
                      elevation: 4,
                      color: colors.inverseSurface,
                      borderRadius: BorderRadius.circular(16),
                      child: Container(
                        constraints: const BoxConstraints(maxWidth: 480),
                        padding: action == null
                            ? const EdgeInsets.symmetric(
                                horizontal: 16,
                                vertical: 12,
                              )
                            : const EdgeInsets.fromLTRB(16, 4, 6, 4),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (icon != null) ...[
                              Icon(
                                icon,
                                color: colors.inversePrimary,
                                size: 20,
                              ),
                              const SizedBox(width: 8),
                            ],
                            Flexible(
                              child: Text(
                                text,
                                maxLines: 4,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: colors.onInverseSurface,
                                ),
                              ),
                            ),
                            if (action != null)
                              TextButton(
                                onPressed: () {
                                  close();
                                  action.onPressed();
                                },
                                child: Text(
                                  action.label,
                                  style: TextStyle(
                                    color: colors.inversePrimary,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
    _entry = entry;
    entry.addListener(() {
      if (!entry.mounted && _entry == entry) {
        // The entry's notifier cannot be disposed inside its own callback.
        scheduleMicrotask(() {
          if (_entry == entry && !entry.mounted) close();
        });
      }
    });
    overlay.insert(entry);
    _timer = Timer(Duration(seconds: action == null ? 3 : 8), close);
  }
}
