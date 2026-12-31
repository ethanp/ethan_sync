import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:ethan_sync/ethan_sync.dart';
import 'package:ethan_ui/ethan_ui.dart';
import 'package:ethan_ui/testing.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';

/// Set to an absolute directory to also write PNGs of the composer:
/// `flutter test test/feedback_test.dart --dart-define=RENDER_DIR=/dir`
const _renderDirectory = String.fromEnvironment('RENDER_DIR');

/// The nucbox service as the app sees it.
class _FeedbackServer() {
  bool isReachable = true;
  int statusCode = 200;
  final List<http.Request> requests = [];

  FeedbackService get service => FeedbackService(
    resolveBaseUrl: () async => isReachable ? 'http://nucbox.test:3005' : null,
    app: 'workouts',
    password: 'shared password',
    httpClient: MockClient((request) async {
      requests.add(request);
      return http.Response('{}', statusCode);
    }),
  );
}

/// Answers without touching the disk, which a widget test's fake clock stalls.
class _InstantOutbox() implements FeedbackOutbox {
  FeedbackDelivery nextDelivery = FeedbackDelivery.delivered;
  final List<AppFeedback> sent = [];
  int waitingPasses = 0;

  @override
  Future<FeedbackDelivery> send(OutgoingFeedback feedback) async {
    sent.add(feedback as AppFeedback);
    return nextDelivery;
  }

  @override
  Future<void> deliverWaiting() async => waitingPasses++;
}

class _Clipboard({@override final bool readsWithoutAsking = true})
    implements PictureClipboard {
  Uint8List? _picture;
  int? _copy;
  int reads = 0;

  void copy(Uint8List picture) {
    _picture = picture;
    _copy = (_copy ?? 0) + 1;
  }

  /// A picture the user will not let be read.
  void copyRefused() => _copy = (_copy ?? 0) + 1;

  @override
  Future<int?> pictureCopy() async => _copy;

  @override
  Future<Uint8List?> readPicture() async {
    reads++;
    return _picture;
  }
}

AppFeedback _feedback(String message) => AppFeedback.now(
  message: message,
  platform: 'iOS 430x932',
  screenshotPng: Uint8List.fromList([1, 2, 3]),
);

void main() {
  group('outbox', () {
    late Directory directory;
    late _FeedbackServer server;
    late FeedbackOutbox outbox;

    setUp(() {
      directory = Directory.systemTemp.createTempSync('feedback_outbox_');
      addTearDown(() => directory.deleteSync(recursive: true));
      server = _FeedbackServer();
      outbox = FeedbackOutbox(
        service: server.service,
        directory: () async => directory,
      );
    });

    test('delivers under the name of the app, with the password', () async {
      final feedback = _feedback('Bigger digits');

      expect(await outbox.send(feedback), FeedbackDelivery.delivered);

      final http.Request request = server.requests.single;
      expect(request.method, 'PUT');
      expect(request.url.path, '/feedback/${feedback.id}');
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      expect(body['message'], 'Bigger digits');
      expect(base64Decode(body['screenshotPngBase64'] as String), [1, 2, 3]);
      expect(body['app'], 'workouts');
      expect(request.headers['Authorization'], 'Bearer shared password');
      expect(directory.listSync(), isEmpty);
    });

    test('tells listeners once the server has it, not before', () async {
      final service = server.service;
      final watchedOutbox = FeedbackOutbox(
        service: service,
        directory: () async => directory,
      );
      int deliveries = 0;
      service.delivered.listen((_) => deliveries++);

      server.isReachable = false;
      await watchedOutbox.send(_feedback('Sent from the gym'));
      await pumpEventQueue();
      expect(deliveries, 0);

      server.isReachable = true;
      await watchedOutbox.deliverWaiting();
      await pumpEventQueue();
      expect(deliveries, 1);
    });

    test('feedback sent offline goes out later, once and unchanged', () async {
      server.isReachable = false;
      final feedback = _feedback('Sent from the gym');
      expect(await outbox.send(feedback), FeedbackDelivery.waitingForServer);
      await outbox.deliverWaiting();
      expect(server.requests, isEmpty);

      server.isReachable = true;
      final reopenedApp = FeedbackOutbox(
        service: server.service,
        directory: () async => directory,
      );
      await Future.wait([
        reopenedApp.deliverWaiting(),
        reopenedApp.deliverWaiting(),
      ]);
      await reopenedApp.deliverWaiting();

      expect(
        jsonDecode(server.requests.single.body),
        jsonDecode(jsonEncode({...feedback.toJson(), 'app': 'workouts'})),
      );
    });

    test('a follow-up sent offline goes to its feedback later', () async {
      server.isReachable = false;
      final followUp = FeedbackFollowUp.now(
        followUpTo: 'earlier',
        text: 'Also the header',
        pictures: [
          MarkedUpScreenshot(png: Uint8List.fromList([1])),
          MarkedUpScreenshot(
            png: Uint8List.fromList([2]),
            markedPng: Uint8List.fromList([3]),
            markupJson: const {
              'marks': [
                {'note': 'here'},
              ],
            },
          ),
        ],
      );
      expect(await outbox.send(followUp), FeedbackDelivery.waitingForServer);

      server.isReachable = true;
      await outbox.deliverWaiting();

      final http.Request request = server.requests.single;
      expect(request.url.path, '/feedback/earlier/follow-ups/${followUp.id}');
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      expect(body['pictures'], followUp.toJson()['pictures']);
      expect(body['sentAt'], followUp.toJson()['sentAt']);
      expect(directory.listSync(), isEmpty);
    });

    test('a server error waits; a refusal is reported and not kept', () async {
      server.statusCode = 500;
      expect(
        await outbox.send(_feedback('first')),
        FeedbackDelivery.waitingForServer,
      );
      server.statusCode = 401;
      await expectLater(
        outbox.send(_feedback('second')),
        throwsA(isA<FeedbackRefused>()),
      );
      expect(directory.listSync(), hasLength(1));
    });
  });

  group('sending from a screen', () {
    late _InstantOutbox outbox;
    late List<String> tapsUnderneath;

    setUp(() {
      outbox = _InstantOutbox();
      tapsUnderneath = [];
    });

    Future<void> show(
      WidgetTester tester,
      EScreenFixture screen, {
      bool startsWithScreenshot = true,
      String? unlockPin,
      PictureClipboard? clipboard,
      PreferredSizeWidget? topBar,
    }) async {
      await tester.runAsync(ETheme.loadAssetsForWidgetTests);
      screen.apply(tester);
      final navigatorKey = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        RepaintBoundary(
          key: const ValueKey('sheet'),
          child: EApp(
            displayName: 'Workouts',
            unlockPin: unlockPin,
            navigatorKey: navigatorKey,
            aroundRoutes: (routes) => SendFeedbackAnywhere(
              appName: 'Workouts',
              outbox: outbox,
              navigatorKey: navigatorKey,
              startsWithScreenshot: startsWithScreenshot,
              clipboard: clipboard,
              routes: routes,
            ),
            home: Scaffold(
              appBar: topBar ?? AppBar(title: const Text('Today')),
              body: ListView(
                children: [
                  for (var set = 1; set <= 12; set++)
                    ListTile(
                      title: Text('Kettlebell swing, set $set'),
                      subtitle: const Text('15 reps at 24 kg'),
                      onTap: () => tapsUnderneath.add('tap'),
                      onLongPress: () => tapsUnderneath.add('long press'),
                    ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump();
    }

    /// Pictures are encoded and decoded off the fake clock, taking longer the
    /// busier the machine is, so this waits for what they lead to. A wait that
    /// never ends is stopped by the test's own time limit.
    Future<void> pumpUntil(WidgetTester tester, bool Function() isDone) async {
      while (!isDone()) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
      await tester.pump(const Duration(milliseconds: 400));
    }

    Future<void> pumpUntilFound(WidgetTester tester, Finder finder) =>
        pumpUntil(tester, () => finder.evaluate().isNotEmpty);

    /// For a touch that must not open the composer: there is nothing to wait
    /// for, only time in which it would have opened.
    Future<void> giveComposerTimeToOpen(WidgetTester tester) async {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 300)),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
    }

    Future<List<TestGesture>> restFingers(
      WidgetTester tester,
      int count,
    ) async => [
      for (var finger = 0; finger < count; finger++)
        await tester.startGesture(
          Offset(100.0 + finger * 70, 300),
          pointer: 10 + finger,
        ),
    ];

    Future<void> holdThreeFingers(WidgetTester tester) async {
      final List<TestGesture> fingers = await restFingers(tester, 3);
      await tester.pump(const Duration(milliseconds: 350));
      for (final finger in fingers) {
        await finger.up();
      }
    }

    Future<void> pressShortcut(WidgetTester tester) async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    }

    Future<void> writePng(WidgetTester tester, String name) async {
      if (_renderDirectory.isEmpty) return;
      await tester.runAsync(() async {
        for (final element in find.byType(Image).evaluate()) {
          await precacheImage((element.widget as Image).image, element);
        }
      });
      await tester.pump();
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(const ValueKey('sheet')),
      );
      await tester.runAsync(() async {
        final ui.Image image = await boundary.toImage(pixelRatio: 2);
        final ByteData? png = await image.toByteData(
          format: ui.ImageByteFormat.png,
        );
        await File('$_renderDirectory/$name.png')
            .writeAsBytes(png!.buffer.asUint8List());
      });
    }

    final macWindow = EScreenFixture.macWindow(width: 1000, height: 700);

    testWidgets('three held fingers send the screen and the message', (
      tester,
    ) async {
      await show(tester, EScreenFixture.ethansIphone);
      await holdThreeFingers(tester);
      await pumpUntilFound(tester, find.byType(FeedbackComposer));

      expect(find.byType(FeedbackComposer), findsOneWidget);
      expect(tapsUnderneath, isEmpty);
      await tester.enterText(
        find.byType(TextField),
        'Show the last weight I used next to each set.',
      );
      await tester.pump();
      await writePng(tester, 'composer_iphone');
      await tester.tap(find.text('Send'));
      await tester.pumpAndSettle();

      expect(find.byType(FeedbackComposer), findsNothing);
      final AppFeedback feedback = outbox.sent.single;
      expect(feedback.message, startsWith('Show the last weight'));
      expect(feedback.platform, 'iOS 430x932');
      final Size pictureSize = (await tester.runAsync(() async {
        final ui.Codec codec = await ui.instantiateImageCodec(
          feedback.screenshotPng!,
        );
        final ui.Image picture = (await codec.getNextFrame()).image;
        return Size(picture.width.toDouble(), picture.height.toDouble());
      }))!;
      expect(pictureSize.longestSide, 2000);
      debugDefaultTargetPlatformOverride = null;
    });

    Future<Size> sizeOfPng(WidgetTester tester, Uint8List png) async =>
        (await tester.runAsync(() async {
          final ui.Codec codec = await ui.instantiateImageCodec(png);
          final ui.Image picture = (await codec.getNextFrame()).image;
          return Size(picture.width.toDouble(), picture.height.toDouble());
        }))!;

    Future<void> dragAcross(
      WidgetTester tester,
      Alignment from,
      Alignment to,
    ) async {
      final Rect canvas = tester.getRect(
        find.byKey(const ValueKey('markup canvas')),
      );
      await tester.dragFrom(
        from.withinRect(canvas),
        to.withinRect(canvas) - from.withinRect(canvas),
      );
      await tester.pump();
    }

    for (final (name, screen) in [
      ('iphone', EScreenFixture.ethansIphone),
      ('mac', macWindow),
    ]) {
      testWidgets('a cropped and marked screenshot is sent ($name)', (
        tester,
      ) async {
        await show(tester, screen, startsWithScreenshot: false);
        screen == macWindow
            ? await pressShortcut(tester)
            : await holdThreeFingers(tester);
        await pumpUntilFound(tester, find.byType(FeedbackComposer));
        await tester.tap(find.text('Mark up'));
        await tester.pumpAndSettle();
        expect(find.byType(FeedbackMarkupEditor), findsOneWidget);

        await tester.tap(find.text('Crop'));
        await tester.pumpAndSettle();
        await dragAcross(
          tester,
          const Alignment(-1, -1),
          const Alignment(1, 0),
        );
        await tester.tap(find.text('Box'));
        await tester.pumpAndSettle();
        await dragAcross(
          tester,
          const Alignment(-0.8, -0.6),
          const Alignment(0.2, -0.2),
        );
        await tester.enterText(
          find.descendant(
            of: find.byType(FeedbackMarkupEditor),
            matching: find.byType(TextField),
          ),
          'Too cramped',
        );
        await tester.tap(find.text('Arrow'));
        await tester.pumpAndSettle();
        // Runs off the picture, so it must stop at the edge.
        await dragAcross(
          tester,
          const Alignment(0, 0.2),
          const Alignment(3, 3),
        );
        await writePng(tester, 'editor_$name');
        await tester.tap(find.text('Done'));
        await tester.pumpAndSettle();
        await writePng(tester, 'composer_marked_$name');
        await tester.tap(find.text('Send'));
        await pumpUntil(tester, () => outbox.sent.isNotEmpty);
        await tester.pumpAndSettle();

        final AppFeedback feedback = outbox.sent.single;
        final Map<String, dynamic> markup = feedback.screenshotMarkup!;
        final Size sent = await sizeOfPng(tester, feedback.screenshotPng!);
        expect(sent, await sizeOfPng(tester, feedback.markedScreenshotPng!));
        expect(sent.width, markup['imageWidth']);
        expect(sent.height, markup['imageHeight']);
        final croppedFrom = markup['croppedFrom'] as Map<String, dynamic>;
        expect(sent.height, closeTo((croppedFrom['height'] as int) / 2, 4));
        final [box, arrow] = markup['marks'] as List<dynamic>;
        expect(box['note'], 'Too cramped');
        expect(box['x'], closeTo(sent.width * 0.1, 3));
        expect(box['width'], closeTo(sent.width * 0.5, 3));
        expect(arrow['toX'], sent.width);
        expect(arrow['toY'], sent.height);
        debugDefaultTargetPlatformOverride = null;
      });
    }

    testWidgets('feedback can ask for designs first', (tester) async {
      await show(tester, EScreenFixture.ethansIphone);
      await holdThreeFingers(tester);
      await pumpUntilFound(tester, find.byType(FeedbackComposer));
      await tester.enterText(find.byType(TextField), 'Plan a week at a time');
      await tester.tap(find.text('Design first'));
      await tester.pumpAndSettle();
      await writePng(tester, 'composer_design_first_iphone');
      await tester.tap(find.text('Send'));
      await tester.pumpAndSettle();

      final AppFeedback feedback = outbox.sent.single;
      expect(feedback.designFirst, isTrue);
      expect(AppFeedback.fromJson(feedback.toJson()).designFirst, isTrue);
    });

    testWidgets('a Mac top bar has a Feedback button that opens the form', (
      tester,
    ) async {
      await show(tester, macWindow, topBar: const EAppHeader(title: 'Today'));
      await writePng(tester, 'header_feedback_button_mac');
      await tester.tap(find.text('Feedback'));
      await pumpUntilFound(tester, find.text('Feedback on Workouts'));
      expect(find.text('Feedback on Workouts'), findsOneWidget);
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('a phone top bar has no Feedback button', (tester) async {
      await show(
        tester,
        EScreenFixture.ethansIphone,
        topBar: const EAppHeader(title: 'Today'),
      );
      expect(find.text('Feedback'), findsNothing);
      debugDefaultTargetPlatformOverride = null;
    });

    Future<Uint8List> drawnPicture(WidgetTester tester, Color color) async =>
        (await tester.runAsync(() async {
          final recorder = ui.PictureRecorder();
          final Canvas canvas = Canvas(recorder)
            ..drawColor(const Color(0xFFF2EEE6), BlendMode.src)
            ..drawCircle(
              const Offset(110, 110),
              70,
              Paint()
                ..color = color
                ..style = PaintingStyle.stroke
                ..strokeWidth = 24,
            );
          for (var line = 0; line < 4; line++) {
            canvas.drawRect(
              Rect.fromLTWH(220, 60.0 + line * 32, 120 - line * 12, 16),
              Paint()..color = const Color(0xFFB9B1A5),
            );
          }
          final ui.Image picture = await recorder.endRecording().toImage(
            380,
            220,
          );
          final ByteData? png = await picture.toByteData(
            format: ui.ImageByteFormat.png,
          );
          return png!.buffer.asUint8List();
        }))!;

    Future<void> composeWithClipboard(
      WidgetTester tester,
      EScreenFixture screen,
      _Clipboard clipboard,
    ) async {
      await show(
        tester,
        screen,
        startsWithScreenshot: false,
        clipboard: clipboard,
      );
      SendFeedbackAnywhere.composerOpenerOf(
        tester.element(find.text('Today')),
      )!();
      await pumpUntilFound(tester, find.byType(FeedbackComposer));
    }

    Future<void> pressPaste(WidgetTester tester) async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
      await tester.pump();
    }

    void copyText(WidgetTester tester, String text) {
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async => switch (call.method) {
          'Clipboard.getData' => {'text': text},
          'Clipboard.hasStrings' => {'value': true},
          _ => null,
        },
      );
    }

    testWidgets('Cmd+V attaches the copied picture, and text otherwise', (
      tester,
    ) async {
      final clipboard = _Clipboard();
      await composeWithClipboard(tester, macWindow, clipboard);
      expect(find.text('Picture on the clipboard'), findsNothing);

      copyText(tester, 'A rest timer. ');
      await pressPaste(tester);
      await pumpUntilFound(tester, find.text('A rest timer. '));
      expect(find.text('A rest timer. '), findsOneWidget);

      clipboard.copy(await drawnPicture(tester, const Color(0xFFE8613C)));
      await pressPaste(tester);
      await pumpUntilFound(tester, find.byTooltip('Remove picture 1'));
      await pressPaste(tester);
      await pumpUntilFound(tester, find.byTooltip('Remove picture 2'));
      expect(find.byTooltip('Remove picture 2'), findsOneWidget);
      expect(find.text('A rest timer. '), findsOneWidget, reason: 'no text');

      await tester.tap(find.byTooltip('Remove picture 2'));
      await tester.pump();
      await tester.tap(find.text('Send'));
      await tester.pumpAndSettle();

      final AppFeedback feedback = outbox.sent.single;
      expect(feedback.pictures, hasLength(1));
      expect(
        await sizeOfPng(tester, feedback.pictures.single.png),
        const Size(380, 220),
      );
      expect(
        AppFeedback.fromJson(feedback.toJson()).pictures.single.png,
        feedback.pictures.single.png,
      );
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('the copied picture is offered until it is added', (
      tester,
    ) async {
      final clipboard = _Clipboard();
      await composeWithClipboard(tester, macWindow, clipboard);
      clipboard.copy(await drawnPicture(tester, const Color(0xFF4CC3A0)));
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('Picture on the clipboard'), findsOneWidget);
      expect(find.text('Or press Cmd+V'), findsOneWidget);

      await tester.tap(find.text('Add'));
      await pumpUntilFound(tester, find.byTooltip('Remove picture 1'));
      await tester.pump(const Duration(seconds: 2));
      expect(find.text('Picture on the clipboard'), findsNothing);
      expect(find.byTooltip('Remove picture 1'), findsOneWidget);

      await tester.enterText(
        find.byType(TextField),
        'A rest timer I can set per exercise. Lay it out like this, with the '
        'ring this thick.',
      );
      clipboard.copy(await drawnPicture(tester, const Color(0xFFE8613C)));
      await tester.pump(const Duration(seconds: 1));
      await writePng(tester, 'composer_picture_offer_mac');

      for (var added = 1; added < OutgoingFeedback.maxPictures; added++) {
        await pressPaste(tester);
        await pumpUntilFound(
          tester,
          find.byTooltip('Remove picture ${added + 1}'),
        );
      }
      expect(find.text('Picture on the clipboard'), findsNothing);
      await pressPaste(tester);
      expect(find.text('Only 6 pictures fit.'), findsOneWidget);
      await writePng(tester, 'composer_picture_full_mac');
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('on iPhone the menu pastes a picture, read only when asked', (
      tester,
    ) async {
      final clipboard = _Clipboard(readsWithoutAsking: false)
        ..copy(await drawnPicture(tester, const Color(0xFFE8613C)));
      await composeWithClipboard(
        tester,
        EScreenFixture.ethansIphone,
        clipboard,
      );
      expect(find.text('iOS may ask to allow it'), findsOneWidget);
      expect(clipboard.reads, 0);
      await tester.enterText(
        find.byType(TextField),
        'A rest timer I can set per exercise.',
      );
      await writePng(tester, 'composer_picture_offer_iphone');

      await tester.longPress(find.byType(TextField));
      await tester.pumpAndSettle();
      await writePng(tester, 'composer_picture_menu_iphone');
      await tester.tap(find.text('Paste'));
      await pumpUntilFound(tester, find.byTooltip('Remove picture 1'));
      expect(clipboard.reads, 1);
      expect(find.byTooltip('Remove picture 1'), findsOneWidget);
      await writePng(tester, 'composer_picture_pasted_iphone');
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('a refused read attaches nothing and can be tried again', (
      tester,
    ) async {
      final clipboard = _Clipboard(readsWithoutAsking: false)..copyRefused();
      await composeWithClipboard(
        tester,
        EScreenFixture.ethansIphone,
        clipboard,
      );
      await tester.tap(find.text('Add'));
      await tester.pump();
      expect(find.byTooltip('Remove picture 1'), findsNothing);
      expect(find.text('Add'), findsOneWidget);
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('two fingers, a moving finger or a short touch do nothing', (
      tester,
    ) async {
      await show(tester, EScreenFixture.ethansIphone);

      final List<TestGesture> pinch = await restFingers(tester, 2);
      await tester.pump(const Duration(milliseconds: 400));
      for (final finger in pinch) {
        await finger.up();
      }
      final List<TestGesture> swipe = await restFingers(tester, 3);
      await swipe.first.moveBy(const Offset(0, 40));
      await tester.pump(const Duration(milliseconds: 400));
      for (final finger in swipe) {
        await finger.up();
      }
      final List<TestGesture> touch = await restFingers(tester, 3);
      await tester.pump(const Duration(milliseconds: 100));
      for (final finger in touch) {
        await finger.up();
      }
      await giveComposerTimeToOpen(tester);

      expect(find.byType(FeedbackComposer), findsNothing);
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('cannot be opened past the PIN pad', (tester) async {
      await show(tester, EScreenFixture.ethansIphone, unlockPin: '1234');
      await holdThreeFingers(tester);
      await giveComposerTimeToOpen(tester);
      expect(find.byType(FeedbackComposer), findsNothing);
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('a private app leaves the screenshot out unless ticked', (
      tester,
    ) async {
      await show(tester, macWindow, startsWithScreenshot: false);
      await pressShortcut(tester);
      await pumpUntilFound(tester, find.byType(FeedbackComposer));
      await tester.enterText(find.byType(TextField), 'Sort by date');
      await tester.pump();
      await tester.tap(find.text('Send'));
      await tester.pumpAndSettle();
      expect(outbox.sent.single.screenshotPng, isNull);

      await pressShortcut(tester);
      await pumpUntilFound(tester, find.byType(FeedbackComposer));
      await tester.tap(find.text('Screenshot'));
      await tester.pump();
      await tester.tap(find.text('Send'));
      await tester.pumpAndSettle();
      expect(outbox.sent.last.screenshotPng, isNotNull);
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('says when feedback has to wait for the server', (
      tester,
    ) async {
      outbox.nextDelivery = FeedbackDelivery.waitingForServer;
      await show(tester, macWindow);
      expect(outbox.waitingPasses, 1);
      await pressShortcut(tester);
      await pumpUntilFound(tester, find.byType(FeedbackComposer));
      await tester.enterText(find.byType(TextField), 'Wider columns');
      await tester.pump();
      await writePng(tester, 'composer_mac');
      await tester.tap(find.text('Send'));
      await tester.pumpAndSettle();
      expect(find.text('Feedback saved'), findsOneWidget);
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
      expect(find.text('Feedback saved'), findsNothing);
      debugDefaultTargetPlatformOverride = null;
    });
  });
}
