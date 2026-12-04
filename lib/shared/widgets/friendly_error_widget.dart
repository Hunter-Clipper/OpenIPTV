// OpenIPTV, an open-source, ad-free IPTV player.
// Copyright (C) 2026 Hunter-Clipper and OpenIPTV contributors
// SPDX-License-Identifier: GPL-3.0-only
// Source: https://github.com/Hunter-Clipper/OpenIPTV

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

/// Release builds draw a flat grey box where a widget fails to build, which
/// once covered the whole bottom bar (0.15.1 to 0.16.0) with no hint of why.
/// This replaces it with a small, calm placeholder in plain English.
///
/// It leans on nothing a failure could take down with it: no Theme, no
/// Localizations, no Material widgets, only basic widgets and fixed colours.
/// The text is therefore English only.
///
/// Installed by [installFriendlyErrorWidget]; the error itself still goes to
/// `FlutterError.onError`, so anonymous reports (when switched on) see it.
Widget friendlyErrorWidget(FlutterErrorDetails details) =>
    const _FriendlyError();

/// Release and profile builds only: debug keeps Flutter's detailed red screen.
void installFriendlyErrorWidget() {
  if (kDebugMode) return;
  ErrorWidget.builder = friendlyErrorWidget;
}

const _headline = 'Something went wrong here.';
const _hint = 'Go back and try again. If it keeps happening, update OpenIPTV.';

class _FriendlyError extends StatelessWidget {
  const _FriendlyError();

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.ltr,
      child: LayoutBuilder(builder: (context, box) {
        final tiny = (box.hasBoundedWidth && box.maxWidth < 110) ||
            (box.hasBoundedHeight && box.maxHeight < 56);
        final roomy = !tiny &&
            (!box.hasBoundedHeight || box.maxHeight >= 110) &&
            (!box.hasBoundedWidth || box.maxWidth >= 220);
        const ink = Color(0xFFB9BCCB);
        const style = TextStyle(
          color: ink,
          fontSize: 14,
          height: 1.3,
          decoration: TextDecoration.none,
          fontWeight: FontWeight.w500,
        );
        final Widget content = tiny
            ? const Text('!',
                style: TextStyle(
                  color: ink,
                  fontSize: 18,
                  decoration: TextDecoration.none,
                  fontWeight: FontWeight.w700,
                ))
            : Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text(_headline,
                        textAlign: TextAlign.center, style: style),
                    if (roomy) ...[
                      const SizedBox(height: 6),
                      Text(_hint,
                          textAlign: TextAlign.center,
                          style: style.copyWith(
                              fontSize: 12, fontWeight: FontWeight.w400)),
                    ],
                  ],
                ),
              );
        return DecoratedBox(
          decoration: BoxDecoration(
            color: const Color(0xFF1C1C24),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Align(
            alignment: Alignment.center,
            // Wraps the hint when the slot has no width limit (a side rail).
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 280),
              child: content,
            ),
          ),
        );
      }),
    );
  }
}
