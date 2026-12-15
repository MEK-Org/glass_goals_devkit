@TestOn('browser')
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:goals_ui_core/core.dart';
import 'package:web/web.dart' as web;

web.KeyboardEvent _specialPasteKeyDown() => web.KeyboardEvent(
      'keydown',
      web.KeyboardEventInit(
        key: 'v',
        code: 'KeyV',
        ctrlKey: true,
        shiftKey: true,
        bubbles: true,
      ),
    );

web.ClipboardEvent _clipboardEvent(String type, web.DataTransfer data) =>
    web.ClipboardEvent(
      type,
      web.ClipboardEventInit(
        clipboardData: data,
        bubbles: true,
        cancelable: true,
      ),
    );

const _appCopy = NativeClipboardData(representations: {
  'application/x-example-private': 'source-record',
  'text/plain': 'source',
});

void _dispatchCopy(web.EventTarget target) {
  target.dispatchEvent(_clipboardEvent('copy', web.DataTransfer()));
}

void _dispatchSpecialPaste(String plainText) {
  web.document.dispatchEvent(_specialPasteKeyDown());
  web.document.dispatchEvent(_clipboardEvent(
    'paste',
    web.DataTransfer()..setData('text/plain', plainText),
  ));
}

void main() {
  test(
      'clipboard HTML restores private data after the source page loses ownership',
      () {
    NativeClipboardData? received;
    final bridge = NativeClipboardBridge(
      isActive: () => true,
      onCopy: () => const NativeClipboardData(representations: {
        'application/x-example-private': 'source-record',
        'text/html': '<strong>source</strong>',
        'text/plain': 'source',
      }),
      onCut: () {},
      onPaste: (data) => received = data,
    );
    addTearDown(bridge.dispose);
    final copied = web.DataTransfer();
    web.document.dispatchEvent(_clipboardEvent('copy', copied));
    web.window.dispatchEvent(web.Event('blur'));
    // A new page can receive HTML from the clipboard without having copied.
    final incoming = web.DataTransfer()
      ..setData('text/html', copied.getData('text/html'))
      ..setData('text/plain', 'source');
    web.document.dispatchEvent(_clipboardEvent('paste', incoming));
    expect(received?.read('application/x-example-private'), 'source-record');
    expect(received?.read('text/html'), '<strong>source</strong>');

    incoming.setData('text/plain', 'different');
    web.document.dispatchEvent(_clipboardEvent('paste', incoming));
    expect(received?.read('application/x-example-private'), isEmpty);
    expect(received?.read('text/plain'), 'different');
  });

  test('malformed clipboard HTML stays external data', () {
    NativeClipboardData? received;
    final bridge = NativeClipboardBridge(
      isActive: () => true,
      onCopy: () => null,
      onCut: () {},
      onPaste: (data) => received = data,
    );
    addTearDown(bridge.dispose);
    for (final envelope in [
      'not-base64!',
      'W10=',
      'eyJ0ZXh0L3BsYWluIjoxfQ=='
    ]) {
      final incoming = web.DataTransfer()
        ..setData('text/html',
            '<span data-goals-clipboard-v1="$envelope"></span>source')
        ..setData('text/plain', 'source');
      web.document.dispatchEvent(_clipboardEvent('paste', incoming));
      expect(received?.read('application/x-example-private'), isEmpty);
      expect(received?.read('text/plain'), 'source');
    }
  });

  test('restores app copy representations for stripped special paste only', () {
    NativeClipboardData? received;
    final bridge = NativeClipboardBridge(
      isActive: () => true,
      onCopy: () => const NativeClipboardData(representations: {
        'application/x-example-private': 'source-record',
        'text/html': '<strong>source</strong>',
        'text/plain': 'source',
      }),
      onCut: () {},
      onPaste: (data) => received = data,
    );
    addTearDown(bridge.dispose);

    final copyData = web.DataTransfer();
    web.document.dispatchEvent(_clipboardEvent('copy', copyData));

    web.document.dispatchEvent(_specialPasteKeyDown());
    final stripped = web.DataTransfer()..setData('text/plain', 'source');
    web.document.dispatchEvent(_clipboardEvent('paste', stripped));
    expect(received?.preferPlainText, isTrue);
    expect(received?.read('application/x-example-private'), 'source-record');
    expect(received?.read('text/plain'), 'source');

    web.document.dispatchEvent(_specialPasteKeyDown());
    final external = web.DataTransfer()..setData('text/plain', 'external');
    web.document.dispatchEvent(_clipboardEvent('paste', external));
    expect(received?.read('application/x-example-private'), isEmpty);
    expect(received?.read('text/plain'), 'external');

    final ordinary = web.DataTransfer()
      ..setData('application/x-example-private', 'ordinary-private')
      ..setData('text/plain', 'source');
    web.document.dispatchEvent(_clipboardEvent('paste', ordinary));
    expect(received?.preferPlainText, isFalse);
    expect(received?.read('application/x-example-private'), 'ordinary-private');
  });

  test('a disposed bridge stops handling clipboard events', () {
    var consulted = 0;
    NativeClipboardBridge(
      isActive: () {
        consulted++;
        return true;
      },
      onCopy: () => _appCopy,
      onCut: () {},
      onPaste: (_) => fail('disposed bridge must not receive paste'),
    ).dispose();

    _dispatchCopy(web.document);
    _dispatchSpecialPaste('source');

    expect(consulted, 0);
  });

  test(
      'a copy handled outside the active bridge invalidates provenance '
      'even when its text is identical', () {
    var active = true;
    NativeClipboardData? received;
    final bridge = NativeClipboardBridge(
      isActive: () => active,
      onCopy: () => _appCopy,
      onCut: () {},
      onPaste: (data) => received = data,
    );
    addTearDown(bridge.dispose);
    final external = web.HTMLTextAreaElement()..value = 'source';
    web.document.body!.append(external);
    addTearDown(() => external.remove());

    _dispatchCopy(web.document);
    active = false;
    _dispatchCopy(external);
    active = true;
    _dispatchSpecialPaste('source');

    expect(received?.preferPlainText, isTrue);
    expect(received?.read('application/x-example-private'), isEmpty);
    expect(received?.read('text/plain'), 'source');
  });

  test('an inactive bridge instance does not erase the active app copy', () {
    NativeClipboardData? received;
    final source = NativeClipboardBridge(
      isActive: () => true,
      onCopy: () => _appCopy,
      onCut: () {},
      onPaste: (data) => received = data,
    );
    addTearDown(source.dispose);
    final inactive = NativeClipboardBridge(
      isActive: () => false,
      onCopy: () => null,
      onCut: () {},
      onPaste: (_) => fail('inactive bridge must not receive paste'),
    );
    addTearDown(inactive.dispose);

    _dispatchCopy(web.document);
    _dispatchSpecialPaste('source');

    expect(received?.read('application/x-example-private'), 'source-record');
  });

  for (final transition in ['blur', 'visibilitychange']) {
    test('a $transition transition invalidates provenance', () {
      NativeClipboardData? received;
      final bridge = NativeClipboardBridge(
        isActive: () => true,
        onCopy: () => _appCopy,
        onCut: () {},
        onPaste: (data) => received = data,
      );
      addTearDown(bridge.dispose);

      _dispatchCopy(web.document);
      final web.EventTarget target =
          transition == 'blur' ? web.window : web.document;
      target.dispatchEvent(web.Event(transition));
      _dispatchSpecialPaste('source');

      expect(received?.read('application/x-example-private'), isEmpty);
      expect(received?.read('text/plain'), 'source');
    });
  }
}
