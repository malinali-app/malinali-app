import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:malinali/services/marian_runtime.dart';
import 'package:malinali/services/text_translator.dart';
import 'package:malinali/services/translation_model_service.dart';
import 'package:malinali/services/voice_preferences.dart';
import 'package:malinali/services/voice_speech_resolver.dart';
import 'package:malinali/services/voice_turn_pipeline.dart';
import 'package:malinali/services/whisper_speech_service.dart';
import 'package:malinali/services/whisper_specialist_models.dart';

class _FakeWhisper extends Fake implements WhisperSpeechService {
  String transcript = 'hello';
  WhisperSpecialistPack? pack;
  WhisperModel generic = WhisperModel.small;
  String? language;
  bool? translate;
  int released = 0;
  bool genericDownloaded = true;
  bool specialistDownloaded = true;
  bool acceptSpecialistDownload = true;
  int genericEnsureCalls = 0;

  @override
  Future<void> setActivePack(WhisperSpecialistPack? p) async {
    pack = p;
  }

  @override
  Future<void> setGenericModel(WhisperModel model) async {
    generic = model;
  }

  @override
  Future<String> ensureGenericModel([
    WhisperModel? model,
    void Function(int, int)? onProgress,
  ]) async {
    genericEnsureCalls++;
    genericDownloaded = true;
    return 'ok';
  }

  @override
  Future<String> downloadSpecialist(
    WhisperSpecialistPack pack, {
    void Function(int received, int total)? onProgress,
  }) async {
    if (acceptSpecialistDownload) specialistDownloaded = true;
    return 'ok';
  }

  @override
  Future<String> ensureModel() async => 'ok';

  @override
  Future<bool> isGenericDownloaded(WhisperModel model) async =>
      genericDownloaded;

  @override
  Future<bool> isSpecialistDownloaded(WhisperSpecialistPack pack) async =>
      specialistDownloaded;

  @override
  Future<void> releaseParkedModel() async {
    released++;
  }

  @override
  Future<String> transcribeWav(
    String audioPath, {
    void Function(int percent)? onProgress,
    String? language,
    bool? translate,
  }) async {
    this.language = language;
    this.translate = translate;
    return transcript;
  }
}

class _FakeModelService extends Fake implements TranslationModelService {
  final Map<String, bool> downloaded = {};

  @override
  Future<bool> isModelDownloaded(TranslationModel model) async =>
      downloaded[model.modelId] ?? true;

  @override
  Future<Directory> downloadModel(
    TranslationModel model, {
    void Function(int received, int total)? onProgress,
  }) async {
    downloaded[model.modelId] = true;
    return Directory.systemTemp;
  }
}

class _TrackingTranslator implements TextTranslator {
  bool disposed = false;
  DecodeConfig? lastConfig;

  @override
  Future<String> translate(
    String text, {
    DecodeConfig config = kStreetDecodeConfig,
  }) async {
    lastConfig = config;
    return text;
  }

  @override
  void dispose() {
    disposed = true;
  }
}

void main() {
  test('generic path: Whisper English then Marian English→target', () async {
    final whisper = _FakeWhisper()..transcript = 'good morning';
    final models = _FakeModelService();
    VoiceTurnPipeline(
      whisper: whisper,
      modelService: models,
    );
    final plan = const VoiceSpeechResolver().resolve(
      const VoicePreferences(
        sourceIso: 'sw',
        targetIso: 'fr',
        whisperSize: VoiceWhisperSize.quality,
      ),
    );

    expect(plan.strategy, VoiceSpeechStrategy.genericTranslate);
    await whisper.setGenericModel(plan.genericModel);
    await whisper.setActivePack(null);
    final english = await whisper.transcribeWav('/tmp/a.wav');
    expect(english, 'good morning');
    expect(plan.englishToTarget?.modelId, 'malinali-app/opus-mt-en-fr-onnx');
    expect(whisper.pack, isNull);
  });

  test('Yoruba to French exposes the direct Marian model', () {
    final plan = const VoiceSpeechResolver().resolve(
      const VoicePreferences(
        sourceIso: 'yo',
        targetIso: 'fr',
        whisperSize: VoiceWhisperSize.quality,
      ),
    );
    expect(plan.strategy, VoiceSpeechStrategy.directTranslate);
    expect(plan.marianDownloads.map((m) => m.modelId).toList(), [
      'malinali-app/opus-mt-yo-fr',
    ]);
  });

  test('Spanish to French keeps the Spanish transcript and uses es→fr', () async {
    final whisper = _FakeWhisper()..transcript = 'Me llamo Ana';
    final seen = <String, String>{};
    final plan = const VoiceSpeechResolver().resolve(
      const VoicePreferences(
        sourceIso: 'es',
        targetIso: 'fr',
        whisperSize: VoiceWhisperSize.quality,
      ),
    );
    final turn = await VoiceTurnPipeline(
      whisper: whisper,
      modelService: _FakeModelService(),
      translate: (model, text) async {
        seen[model.modelId] = text;
        if (model.modelId == 'Xenova/opus-mt-es-fr') return 'Je m\'appelle Ana';
        throw StateError('unexpected model ${model.modelId}');
      },
    ).run(wavPath: 'spanish.wav', plan: plan);

    expect(plan.strategy, VoiceSpeechStrategy.directTranslate);
    expect(whisper.language, 'es');
    expect(whisper.translate, isFalse);
    expect(whisper.pack, isNull);
    expect(seen['Xenova/opus-mt-es-fr'], 'Me llamo Ana');
    expect(turn.sourceTranscript, 'Me llamo Ana');
    expect(turn.targetText, 'Je m\'appelle Ana');
  });

  test('Portuguese to English prefixes the Romance model with >>pt<<', () async {
    final whisper = _FakeWhisper()..transcript = 'Olá mundo';
    final seen = <String, String>{};
    final plan = const VoiceSpeechResolver().resolve(
      const VoicePreferences(
        sourceIso: 'pt',
        targetIso: 'en',
        whisperSize: VoiceWhisperSize.quality,
      ),
    );
    final turn = await VoiceTurnPipeline(
      whisper: whisper,
      modelService: _FakeModelService(),
      translate: (model, text) async {
        seen[model.modelId] = text;
        if (model.modelId == 'Xenova/opus-mt-ROMANCE-en') return 'Hello world';
        throw StateError('unexpected model ${model.modelId}');
      },
    ).run(wavPath: 'portuguese.wav', plan: plan);

    expect(whisper.language, 'pt');
    expect(whisper.translate, isFalse);
    expect(seen['Xenova/opus-mt-ROMANCE-en'], '>>pt<< Olá mundo');
    expect(turn.sourceTranscript, 'Olá mundo');
    expect(turn.targetText, 'Hello world');
  });

  test('Arabic to French runs arabic-small then ar→en then en→fr', () async {
    final whisper = _FakeWhisper()..transcript = 'اسمي محمد';
    final seen = <String, String>{};
    final plan = const VoiceSpeechResolver().resolve(
      const VoicePreferences(
        sourceIso: 'ar',
        targetIso: 'fr',
        whisperSize: VoiceWhisperSize.quality,
      ),
    );
    final turn = await VoiceTurnPipeline(
      whisper: whisper,
      modelService: _FakeModelService(),
      translate: (model, text) async {
        seen[model.modelId] = text;
        switch (model.modelId) {
          case 'Xenova/opus-mt-ar-en':
            return 'My name is Mohamed';
          case 'malinali-app/opus-mt-en-fr-onnx':
            return 'Je m\'appelle Mohamed';
        }
        throw StateError('unexpected model ${model.modelId}');
      },
    ).run(wavPath: 'arabic.wav', plan: plan);

    expect(plan.strategy, VoiceSpeechStrategy.transcribeThenMarianToEnglish);
    expect(whisper.language, 'ar');
    expect(whisper.translate, isFalse);
    expect(whisper.pack?.id, 'arabic-small');
    expect(seen['Xenova/opus-mt-ar-en'], 'اسمي محمد');
    expect(seen['malinali-app/opus-mt-en-fr-onnx'], 'My name is Mohamed');
    expect(turn.sourceTranscript, 'اسمي محمد');
    expect(turn.englishText, 'My name is Mohamed');
    expect(turn.targetText, 'Je m\'appelle Mohamed');
  });

  test('Wolof cascade runs wolof-small then wo→en then en→fr', () async {
    final whisper = _FakeWhisper()..transcript = 'Nanga def';
    final seen = <String, String>{};
    final partials = <VoiceTurn>[];
    final plan = const VoiceSpeechResolver().resolve(
      const VoicePreferences(
        sourceIso: 'wo',
        targetIso: 'fr',
        whisperSize: VoiceWhisperSize.quality,
      ),
    );
    final turn = await VoiceTurnPipeline(
      whisper: whisper,
      modelService: _FakeModelService(),
      translate: (model, text) async {
        seen[model.modelId] = text;
        switch (model.modelId) {
          case 'malinali-app/traduction-wolof-en-onnx':
            return 'How are you';
          case 'malinali-app/opus-mt-en-fr-onnx':
            return 'Comment allez-vous';
        }
        throw StateError('unexpected model ${model.modelId}');
      },
    ).run(
      wavPath: 'nanga_def.wav',
      plan: plan,
      onTranscriptReady: partials.add,
    );

    expect(plan.strategy, VoiceSpeechStrategy.transcribeThenMarianToEnglish);
    expect(plan.whisperLanguage, 'en');
    expect(plan.translateToEnglish, isFalse);
    expect(whisper.language, 'en');
    expect(whisper.translate, isFalse);
    expect(whisper.pack?.id, 'wolof-small');
    expect(whisper.released, 1);
    expect(seen['malinali-app/traduction-wolof-en-onnx'], 'Nanga def');
    expect(seen['malinali-app/opus-mt-en-fr-onnx'], 'How are you');
    expect(turn.sourceTranscript, 'Nanga def');
    expect(turn.englishText, 'How are you');
    expect(turn.targetText, 'Comment allez-vous');
    expect(turn.isTranslating, isFalse);
    expect(turn.timings, isNotNull);
    expect(partials, isNotEmpty);
    expect(partials.first.sourceTranscript, 'Nanga def');
    expect(partials.first.isTranslating, isTrue);
    expect(partials.first.targetText, isEmpty);
  });

  test('French→Wolof is Whisper English then English→Wolof only', () async {
    final whisper = _FakeWhisper()..transcript = 'Hello, how are you?';
    final seen = <String, String>{};
    final plan = const VoiceSpeechResolver().resolve(
      const VoicePreferences(
        sourceIso: 'fr',
        targetIso: 'wo',
        whisperSize: VoiceWhisperSize.quality,
      ),
    );
    final turn = await VoiceTurnPipeline(
      whisper: whisper,
      modelService: _FakeModelService(),
      translate: (model, text) async {
        seen[model.modelId] = text;
        switch (model.modelId) {
          case 'malinali-app/traduction-en-wolof-onnx':
            expect(text.startsWith('>>wol<< '), isTrue);
            expect(text, contains('Hello, how are you?'));
            return 'Nanga def';
        }
        throw StateError('unexpected model ${model.modelId}');
      },
    ).run(wavPath: 'bonjour.wav', plan: plan);

    expect(plan.strategy, VoiceSpeechStrategy.genericTranslate);
    expect(plan.genericModel.modelName, 'small');
    expect(whisper.language, 'fr');
    expect(whisper.translate, isTrue);
    expect(whisper.pack, isNull);
    expect(seen.containsKey('malinali-app/opus-mt-fr-en-onnx'), isFalse);
    expect(turn.sourceTranscript, 'Hello, how are you?');
    expect(turn.englishText, isNull);
    expect(turn.targetText, 'Nanga def');
  });

  test('recording gate waits until the English→Wolof pack is downloaded', () async {
    final models = _FakeModelService()
      ..downloaded['malinali-app/traduction-en-wolof-onnx'] = false;
    final pipeline = VoiceTurnPipeline(
      whisper: _FakeWhisper(),
      modelService: models,
    );
    final plan = const VoiceSpeechResolver().resolve(
      const VoicePreferences(
        sourceIso: 'fr',
        targetIso: 'wo',
        whisperSize: VoiceWhisperSize.compact,
      ),
    );
    final statuses = <String>[];

    expect(plan.genericModel.modelName, 'tiny');
    expect(plan.translateToEnglish, isTrue);
    expect(await pipeline.modelsReady(plan), isFalse);
    await pipeline.ensureModels(plan, onStatus: statuses.add);
    expect(await pipeline.modelsReady(plan), isTrue);
    expect(models.downloaded['malinali-app/opus-mt-fr-en-onnx'], isNull);
    expect(
      models.downloaded['malinali-app/traduction-en-wolof-onnx'],
      isTrue,
    );
    expect(statuses, ['Téléchargement du modèle de traduction…']);
  });

  test('English→Wolof stays blocked until the speech model is on disk', () async {
    final whisper = _FakeWhisper()..genericDownloaded = false;
    final models = _FakeModelService()
      ..downloaded['malinali-app/traduction-en-wolof-onnx'] = true;
    final pipeline = VoiceTurnPipeline(
      whisper: whisper,
      modelService: models,
    );
    final plan = const VoiceSpeechResolver().resolve(
      const VoicePreferences(
        sourceIso: 'en',
        targetIso: 'wo',
        whisperSize: VoiceWhisperSize.quality,
        useFastSttForEnFr: false,
      ),
    );

    expect(plan.needsGenericWhisper, isTrue);
    expect(plan.specialist, isNull);
    expect(await pipeline.modelsReady(plan), isFalse);

    await pipeline.ensureModels(plan);

    expect(whisper.genericEnsureCalls, 1);
    expect(await pipeline.modelsReady(plan), isTrue);
  });

  test('fast English→Wolof stays blocked until the Kroko pack is on disk', () async {
    final whisper = _FakeWhisper()
      ..specialistDownloaded = false
      ..acceptSpecialistDownload = false;
    final models = _FakeModelService()
      ..downloaded['malinali-app/traduction-en-wolof-onnx'] = true;
    final pipeline = VoiceTurnPipeline(
      whisper: whisper,
      modelService: models,
    );
    final plan = const VoiceSpeechResolver().resolve(
      const VoicePreferences(
        sourceIso: 'en',
        targetIso: 'wo',
        whisperSize: VoiceWhisperSize.quality,
        useFastSttForEnFr: true,
      ),
    );

    expect(plan.specialist?.id, 'icefall-en');
    expect(await pipeline.modelsReady(plan), isFalse);
    expect(
      pipeline.ensureModels(plan),
      throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'message',
          'Les modèles de cette paire ne sont pas prêts.',
        ),
      ),
    );
  });

  test('first Marian hop for Wolof cascade is wo→en not en→fr', () {
    final plan = const VoiceSpeechResolver().resolve(
      const VoicePreferences(
        sourceIso: 'wo',
        targetIso: 'fr',
        whisperSize: VoiceWhisperSize.quality,
      ),
    );
    expect(
      VoiceTurnPipeline.firstMarianHop(plan)?.modelId,
      'malinali-app/traduction-wolof-en-onnx',
    );
  });

  test('defaults French→Wolof first Marian hop is English→Wolof', () {
    final plan =
        const VoiceSpeechResolver().resolve(VoicePreferences.defaults);
    expect(plan.translateToEnglish, isTrue);
    expect(
      VoiceTurnPipeline.firstMarianHop(plan)?.modelId,
      'malinali-app/traduction-en-wolof-onnx',
    );
  });

  test('VoiceStageTimings bottleneck prefers the slower family', () {
    const whisperHeavy = VoiceStageTimings(
      whisperMs: 8000,
      releaseMs: 50,
      marianHops: [
        MarianHopTiming(modelId: 'a', loadMs: 500, translateMs: 200),
      ],
      totalMs: 9000,
    );
    expect(whisperHeavy.bottleneck, 'whisper');
    const marianHeavy = VoiceStageTimings(
      whisperMs: 1000,
      releaseMs: 50,
      marianHops: [
        MarianHopTiming(modelId: 'a', loadMs: 2000, translateMs: 500),
        MarianHopTiming(modelId: 'b', loadMs: 1500, translateMs: 400),
      ],
      totalMs: 5500,
    );
    expect(marianHeavy.bottleneck, 'marian');
    expect(marianHeavy.summaryLine, contains('bottleneck=marian'));
  });

  test('cascade clears MarianRuntime between hops and on turn completion', () async {
    final hop1Session = _TrackingTranslator();
    final hop2Session = _TrackingTranslator();
    final plan = const VoiceSpeechResolver().resolve(
      const VoicePreferences(
        sourceIso: 'wo',
        targetIso: 'fr',
        whisperSize: VoiceWhisperSize.quality,
      ),
    );
    var hop = 0;
    await VoiceTurnPipeline(
      whisper: _FakeWhisper()..transcript = 'Je m\'appelle Pierre.',
      modelService: _FakeModelService(),
      translate: (model, text) async {
        hop++;
        if (hop == 1) {
          MarianRuntime.instance.attach(hop1Session, model);
          return 'My name is Peter.';
        }
        // Hop 1 must have been disposed before hop 2 loads.
        expect(hop1Session.disposed, isTrue);
        expect(MarianRuntime.instance.isReady, isFalse);
        MarianRuntime.instance.attach(hop2Session, model);
        return 'Maa ngi tudd Pierre.';
      },
    ).run(wavPath: 'pierre.wav', plan: plan);

    expect(hop2Session.disposed, isTrue);
    expect(MarianRuntime.instance.isReady, isFalse);
  });

  test('voice pipeline uses greedy kVoiceDecodeConfig (numBeams=1) for Marian hops', () async {
    final translator = _TrackingTranslator();
    final plan = const VoiceSpeechResolver().resolve(
      const VoicePreferences(
        sourceIso: 'sw',
        targetIso: 'fr',
        whisperSize: VoiceWhisperSize.quality,
      ),
    );

    await VoiceTurnPipeline(
      whisper: _FakeWhisper()..transcript = 'Hello world.',
      modelService: _FakeModelService(),
      loadTranslator: (_, __) async => translator,
    ).run(wavPath: 'hello.wav', plan: plan);

    expect(translator.lastConfig, kVoiceDecodeConfig);
    expect(translator.lastConfig?.numBeams, 1);
    expect(translator.disposed, isTrue);
  });
}
