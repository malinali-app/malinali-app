import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:languages_dart/languages_dart.dart';
import 'package:malinali/generated/hf_token.g.dart';
import 'package:malinali/onnx_marian/model_dir.dart';
import 'package:malinali/services/african_helsinki_models.dart';

class TranslationModel {
  final Language sourceLang;
  final Language targetLang;
  final String modelId;
  final bool isAsset;
  /// Private HF repos need a Bearer token (see [hfReadToken] or [authToken]).
  final bool requiresAuth;
  /// Optional per-model HF token (Bring Your Own private repos).
  final String? authToken;
  /// User-added via Advanced / BYO settings.
  final bool isCustom;
  /// Approximate download size shown in the settings confirm dialog.
  final String? downloadSizeHint;
  /// Optional OPUS card score shown discreetly in the model list (e.g. `BLEU 34.1`).
  final String? qualityHint;
  /// Prepended to source text before Marian encode (e.g. `>>wol<< ` for en-mul).
  final String? sourcePrefix;

  /// Xenova Optimum packs that store graphs under `onnx/` and have no
  /// Candle safetensors. Voice downloads them as ONNX.
  static const xenovaOnnxLayoutIds = <String>{
    'Xenova/opus-mt-ar-en',
    'Xenova/opus-mt-es-en',
    'Xenova/opus-mt-es-fr',
    'Xenova/opus-mt-ROMANCE-en',
  };

  /// Optimum ONNX pack (`encoder_model.onnx` + `decoder_with_past_model.onnx`).
  bool get isOnnx =>
      modelId.toLowerCase().endsWith('-onnx') ||
      xenovaOnnxLayoutIds.contains(modelId);

  TranslationModel({
    required this.sourceLang,
    required this.targetLang,
    required this.modelId,
    this.isAsset = false,
    this.requiresAuth = false,
    this.authToken,
    this.isCustom = false,
    this.downloadSizeHint,
    this.qualityHint,
    this.sourcePrefix,
  });

  /// OPUS multilingual packs need a target-language token; bilaterals do not.
  String prepareSourceText(String text) {
    final prefix = sourcePrefix;
    if (prefix == null || prefix.isEmpty) return text;
    if (text.startsWith(prefix)) return text;
    return '$prefix$text';
  }

  String get _sourceName => sourceLang.name.isEmpty ? sourceLang.nameEn : sourceLang.name;
  String get _targetName => targetLang.name.isEmpty ? targetLang.nameEn : targetLang.name;

  String get displayName => '$_sourceName → $_targetName';
  String get displayEnglishName => '${sourceLang.nameEn} → ${targetLang.nameEn}';

  String get pairKey {
    final s = sourceLang.localeIntl.locale.languageCode.toLowerCase();
    final t = targetLang.localeIntl.locale.languageCode.toLowerCase();
    return '$s|$t';
  }

  Map<String, dynamic> toJson() => {
        'modelId': modelId,
        'sourceIso': sourceLang.localeIntl.locale.languageCode,
        'targetIso': targetLang.localeIntl.locale.languageCode,
        'sourceName': _sourceName,
        'targetName': _targetName,
        'requiresAuth': requiresAuth || (authToken != null && authToken!.isNotEmpty),
        'authToken': authToken,
        'isCustom': true,
        'downloadSizeHint': downloadSizeHint,
        'qualityHint': qualityHint,
        'sourcePrefix': sourcePrefix,
      };

  /// Full snapshot for last-selected-model persistence (boot / resume).
  Map<String, dynamic> toPreferenceJson() => {
        'modelId': modelId,
        'sourceIso': sourceLang.localeIntl.locale.languageCode,
        'targetIso': targetLang.localeIntl.locale.languageCode,
        'sourceName': _sourceName,
        'targetName': _targetName,
        'requiresAuth': requiresAuth || (authToken != null && authToken!.isNotEmpty),
        'authToken': authToken,
        'isCustom': isCustom,
        'isAsset': isAsset,
        'downloadSizeHint': downloadSizeHint,
        'qualityHint': qualityHint,
        'sourcePrefix': sourcePrefix,
      };

  static TranslationModel? fromJson(Map<String, dynamic> json) {
    return _fromJsonMap(json, forceCustom: true);
  }

  static TranslationModel? fromPreferenceJson(Map<String, dynamic> json) {
    return _fromJsonMap(json, forceCustom: false);
  }

  static TranslationModel? _fromJsonMap(
    Map<String, dynamic> json, {
    required bool forceCustom,
  }) {
    final modelId = json['modelId'] as String?;
    if (modelId == null || modelId.isEmpty) return null;
    final sourceIso = (json['sourceIso'] as String? ?? '').toLowerCase();
    final targetIso = (json['targetIso'] as String? ?? '').toLowerCase();
    Language? source;
    Language? target;
    try {
      source = Languages.defaultLanguages.firstWhere(
        (l) => l.localeIntl.locale.languageCode.toLowerCase() == sourceIso,
      );
    } catch (_) {
      source = africanLanguageByIso(sourceIso);
    }
    try {
      target = Languages.defaultLanguages.firstWhere(
        (l) => l.localeIntl.locale.languageCode.toLowerCase() == targetIso,
      );
    } catch (_) {
      target = africanLanguageByIso(targetIso);
    }
    // Fulah / Pulaar display name override when persisted as Pulaar.
    if (target != null &&
        (targetIso == 'ff' ||
            targetIso == 'fuv' ||
            (json['targetName'] as String?)?.toLowerCase().contains('pulaar') ==
                true)) {
      target = Language(
        Languages.fulah.localeIntl,
        (json['targetName'] as String?) ?? 'Pulaar',
        'Pulaar',
      );
    }
    if (source == null || target == null) return null;
    final token = json['authToken'] as String?;
    return TranslationModel(
      sourceLang: source,
      targetLang: target,
      modelId: modelId,
      isAsset: json['isAsset'] == true,
      requiresAuth: json['requiresAuth'] == true ||
          (token != null && token.isNotEmpty),
      authToken: token,
      isCustom: forceCustom || json['isCustom'] == true,
      downloadSizeHint: json['downloadSizeHint'] as String?,
      qualityHint: json['qualityHint'] as String?,
      sourcePrefix: json['sourcePrefix'] as String? ??
          _catalogueSourcePrefixFor(modelId),
    );
  }

  static String? _catalogueSourcePrefixFor(String modelId) {
    for (final known in TranslationModelService.candleFineTunes) {
      if (known.modelId == modelId || '${known.modelId}-onnx' == modelId) {
        return known.sourcePrefix;
      }
    }
    return null;
  }
}

class TranslationModelService {
  final Dio _dio = Dio();
  static const String _xenovaAuthor = 'Xenova';

  /// Candle tiny public Helsinki FR→EN (25M params). Used off Windows.
  static final TranslationModel candleBootModel = TranslationModel(
    sourceLang: Languages.french,
    targetLang: Languages.english,
    modelId: 'Helsinki-NLP/opus-mt_tiny_fra-eng',
    downloadSizeHint: '~75 Mo',
  );

  /// Published Optimum ONNX pack for the native decoder (UINT8 + merged).
  static final TranslationModel onnxBootModel = TranslationModel(
    sourceLang: Languages.french,
    targetLang: Languages.english,
    modelId: 'malinali-app/opus-mt_tiny_fra-eng-onnx',
    downloadSizeHint: '~35 Mo',
  );

  /// Boot / written default: ONNX tiny FR→EN (Candle is on-demand only).
  static TranslationModel get defaultBootModel => onnxBootModel;

  /// Pre-defined private models (MOAT) — downloaded on demand from HF.
  static final List<TranslationModel> privateModels = [
    TranslationModel(
      sourceLang: Languages.french,
      targetLang: Language(
        Languages.fulah.localeIntl,
        'Pulaar',
        'Pulaar',
      ),
      modelId: 'flutter-painter/french-fula',
      requiresAuth: true,
      downloadSizeHint: '~285 Mo',
    ),
  ];

  /// Helsinki opus-mt-en-mul target token (ISO 639-3). LocaleNLP/eng_wolof needs it.
  static const kEngWolofSourcePrefix = '>>wol<< ';

  /// Public Candle packs that are fine-tunes, not raw Helsinki OPUS cards.
  /// French → Wolof keeps the opus-mt-fr-en SentencePiece vocab (no resize).
  /// English → Wolof is a dedicated en-mul fine-tune; always prefix `>>wol<< `.
  /// Wolof → English is a dedicated mul-en fine-tune; plain Wolof, no prefix.
  static final List<TranslationModel> candleFineTunes = [
    TranslationModel(
      sourceLang: Languages.french,
      targetLang: Language(
        Languages.wolof.localeIntl,
        'Wolof',
        'Wolof',
      ),
      modelId: 'malinali-app/traduction-fr-wolof',
      downloadSizeHint: '~285 Mo',
      // Direct fine-tune is weak (eval_bleu 9.32). Voice/auto routing skips
      // this pack and cascades FR→EN then LocaleNLP eng_wolof (>>wol<<).
      qualityHint: formatOpusBleuHint('BLEU 9.3'),
    ),
    TranslationModel(
      sourceLang: Languages.english,
      targetLang: Language(
        Languages.wolof.localeIntl,
        'Wolof',
        'Wolof',
      ),
      modelId: 'malinali-app/traduction-en-wolof',
      downloadSizeHint: '~310 Mo',
      // Upstream self-reported BLEU 76.12 on their custom 84k set.
      qualityHint: formatOpusBleuHint('BLEU 76.1'),
      sourcePrefix: kEngWolofSourcePrefix,
    ),
    TranslationModel(
      sourceLang: Language(
        Languages.wolof.localeIntl,
        'Wolof',
        'Wolof',
      ),
      targetLang: Languages.english,
      modelId: 'malinali-app/traduction-wolof-en',
      downloadSizeHint: '~310 Mo',
      // Upstream sacreBLEU 68.51 on their custom 84k set.
      qualityHint: formatOpusBleuHint('BLEU 68.5'),
    ),
  ];

  /// Fetch discoverable models (Xenova + curated African Helsinki bilaterals).
  Future<List<TranslationModel>> fetchAllAvailableModels() async {
    final List<TranslationModel> models = [];
    models.addAll(privateModels);
    models.addAll(candleFineTunes);
    models.addAll(_curatedAfricanHelsinkiModels());
    models.addAll(await loadCustomModels());

    try {
      // 1. Fetch all Xenova models (prioritize for compatibility)
      final xenovaResponse = await _dio.get(
        'https://huggingface.co/api/models',
        queryParameters: {
          'author': _xenovaAuthor,
          'search': 'opus-mt-',
          'expand': 'siblings',
        },
      );
      
      final Set<String> safePairs = {};
      if (xenovaResponse.statusCode == 200) {
        for (var m in xenovaResponse.data) {
          final id = m['id'] as String;
          final name = id.split('/').last;
          if (!name.contains('tc-big')) {
            safePairs.add(name);
          }
        }
        _parseAndAddModels(xenovaResponse.data, models);
      }

      // 2. Fetch other models with explicit safetensors tag
      final marianResponse = await _dio.get(
        'https://huggingface.co/api/models',
        queryParameters: {
          'filter': 'marian,safetensors',
          'expand': 'siblings',
          'sort': 'downloads',
          'direction': '-1',
          'limit': 100,
        },
      );

      if (marianResponse.statusCode == 200) {
        _parseAndAddModels(marianResponse.data, models, safeNames: safePairs);
      }
    } catch (e) {
      print('Error fetching models: $e');
    }

    // One model per language pair (avoids duplicate "English" targets).
    final deduped = dedupeByLanguagePair(models);
    deduped.sort((a, b) => a.displayName.compareTo(b.displayName));
    return deduped;
  }

  /// Curated Helsinki African bilaterals (scores from OPUS cards).
  @visibleForTesting
  List<TranslationModel> debugCuratedAfricanModels() =>
      _curatedAfricanHelsinkiModels();

  List<TranslationModel> _curatedAfricanHelsinkiModels() {
    final out = <TranslationModel>[];
    for (final pair in kAfricanHelsinkiOpusPairs) {
      final source = _getLanguageByIso(pair.sourceIso);
      final target = _getLanguageByIso(pair.targetIso);
      if (source == null || target == null) continue;
      out.add(
        TranslationModel(
          sourceLang: source,
          targetLang: target,
          modelId: pair.modelId,
          downloadSizeHint: '~290 Mo',
          qualityHint: formatOpusBleuHint(pair.qualityHint),
        ),
      );
    }
    return out;
  }

  /// Keep a single model per source→target ISO pair.
  /// Exception: BYO (custom) models are NOT deduped, allowing multiple models per pair.
  /// If a custom model exists for a pair, it hides the non-custom ones for that pair.
  @visibleForTesting
  List<TranslationModel> dedupeByLanguagePair(List<TranslationModel> models) {
    final best = <String, TranslationModel>{};
    final List<TranslationModel> custom = [];
    final Set<String> customPairs = {};
    
    // Collect all custom models
    for (final model in models) {
      if (model.isCustom) {
        custom.add(model);
        customPairs.add(model.pairKey);
      }
    }
    
    // Dedupe non-custom models, skipping those already covered by custom models
    for (final model in models) {
      if (model.isCustom) continue;
      
      final key = model.pairKey;
      if (customPairs.contains(key)) continue;
      
      final current = best[key];
      if (current == null || _modelRank(model) < _modelRank(current)) {
        best[key] = model;
      }
    }
    
    return [...best.values, ...custom];
  }

  int _modelRank(TranslationModel model) {
    if (model.isCustom || model.modelId == 'flutter-painter/french-fula') {
      return 0;
    }
    if (model.modelId == defaultBootModel.modelId) return 1;
    if (model.modelId.startsWith('Xenova/')) return 2;
    if (model.modelId.startsWith('malinali-app/')) return 3;
    if (model.modelId.startsWith('Helsinki-NLP/') &&
        model.qualityHint != null) {
      return 4;
    }
    if (model.requiresAuth) return 5;
    return 6;
  }

  /// Preferred model for a source→target ISO pair from [models].
  TranslationModel? preferredModelForPair(
    List<TranslationModel> models, {
    required String sourceIso,
    required String targetIso,
  }) {
    final s = sourceIso.toLowerCase();
    final t = targetIso.toLowerCase();
    final matches = models
        .where(
          (m) =>
              m.sourceLang.localeIntl.locale.languageCode.toLowerCase() == s &&
              m.targetLang.localeIntl.locale.languageCode.toLowerCase() == t,
        )
        .toList();
    if (matches.isEmpty) return null;
    matches.sort((a, b) => _modelRank(a).compareTo(_modelRank(b)));
    return matches.first;
  }

  Future<File> _customModelsFile() async {
    final docs = await getApplicationDocumentsDirectory();
    final base = Platform.isWindows
        ? 'Malinali_do_not_delete'
        : 'marian_models';
    final dir = Directory(p.join(docs.path, base));
    if (!await dir.exists()) await dir.create(recursive: true);
    return File(p.join(dir.path, 'custom_hf_models.json'));
  }

  Future<List<TranslationModel>> loadCustomModels() async {
    try {
      final file = await _customModelsFile();
      if (!await file.exists()) return [];
      final raw = jsonDecode(await file.readAsString());
      if (raw is! List) return [];
      final out = <TranslationModel>[];
      for (final item in raw) {
        if (item is Map<String, dynamic>) {
          final model = TranslationModel.fromJson(item);
          if (model != null) out.add(model);
        } else if (item is Map) {
          final model = TranslationModel.fromJson(
            item.map((k, v) => MapEntry(k.toString(), v)),
          );
          if (model != null) out.add(model);
        }
      }
      return out;
    } catch (_) {
      return [];
    }
  }

  Future<void> saveCustomModels(List<TranslationModel> models) async {
    final file = await _customModelsFile();
    final payload = models.where((m) => m.isCustom).map((m) => m.toJson()).toList();
    await file.writeAsString(jsonEncode(payload));
  }

  /// Probe a Hugging Face Marian / Candle repo and register it as a custom model.
  Future<TranslationModel> registerHuggingFaceModel({
    required String repoId,
    String? authToken,
    Language? sourceLang,
    Language? targetLang,
  }) async {
    final id = repoId.trim().replaceFirst(RegExp(r'^https?://huggingface\.co/'), '');
    if (!id.contains('/') || id.split('/').length != 2) {
      throw ArgumentError(
        'Identifiant invalide. Attendu: org/nom (ex. Xenova/opus-mt-fr-en).',
      );
    }

    final headers = <String, dynamic>{};
    final token = authToken?.trim();
    if (token != null && token.isNotEmpty) {
      headers['Authorization'] = 'Bearer $token';
    }

    final response = await _dio.get(
      'https://huggingface.co/api/models/$id',
      options: Options(headers: headers.isEmpty ? null : headers),
    );
    if (response.statusCode != 200) {
      throw Exception('Dépôt introuvable ou accès refusé ($id).');
    }

    final data = response.data as Map<String, dynamic>;
    final siblings = (data['siblings'] as List?)
            ?.map((s) => (s as Map)['rfilename'] as String? ?? '')
            .where((s) => s.isNotEmpty)
            .toList() ??
        [];

    final hasConfig = siblings.contains('config.json');
    final hasWeights = siblings.contains('model.safetensors');
    final hasTokJson = siblings.contains('tokenizer.json');
    final hasTokEnc = siblings.contains('tokenizer-enc.json');
    final hasTokDec = siblings.contains('tokenizer-dec.json');
    if (!hasConfig || !hasWeights) {
      throw Exception(
        'Le dépôt doit contenir config.json et model.safetensors '
        '(format Candle / Marian safetensors).',
      );
    }
    if (!hasTokJson && !(hasTokEnc && hasTokDec)) {
      throw Exception(
        'Tokenizer manquant: tokenizer.json '
        'ou la paire tokenizer-enc.json + tokenizer-dec.json.',
      );
    }

    Language? src = sourceLang;
    Language? tgt = targetLang;
    final namePart = id.split('/').last.toLowerCase();
    final parts = namePart.split('-');
    if ((src == null || tgt == null) &&
        parts.length >= 4 &&
        parts[0] == 'opus' &&
        parts[1] == 'mt') {
      src ??= _getLanguageByIso(parts[parts.length - 2]);
      tgt ??= _getLanguageByIso(parts.last);
    }
    if (src == null || tgt == null) {
      throw Exception(
        'Impossible de déduire les langues depuis le nom du dépôt. '
        'Choisissez source et cible manuellement.',
      );
    }

    final model = TranslationModel(
      sourceLang: src,
      targetLang: tgt,
      modelId: id,
      requiresAuth: token != null && token.isNotEmpty,
      authToken: token,
      isCustom: true,
      downloadSizeHint: hasTokEnc ? '~285 Mo' : '~75–150 Mo',
    );

    final custom = await loadCustomModels();
    custom.removeWhere((m) => m.modelId == id);
    custom.add(model);
    await saveCustomModels(custom);
    return model;
  }

  Future<void> removeCustomModel(String modelId) async {
    final custom = await loadCustomModels();
    custom.removeWhere((m) => m.modelId == modelId);
    await saveCustomModels(custom);
  }

  /// Fetch available target languages for a given source language from confirmed compatible models.
  Future<List<TranslationModel>> fetchAvailableModels(Language sourceLang) async {
    final List<TranslationModel> allModels = await fetchAllAvailableModels();
    final sourceIso = sourceLang.localeIntl.locale.languageCode;

    return allModels.where((m) => 
      m.sourceLang.localeIntl.locale.languageCode == sourceIso
    ).toList();
  }

  @visibleForTesting
  void parseAndAddModelsForTesting(
    List<dynamic> data,
    List<TranslationModel> models, {
    Language? sourceLang,
    Set<String>? safeNames,
  }) =>
      _parseAndAddModels(data, models,
          sourceLang: sourceLang, safeNames: safeNames);

  void _parseAndAddModels(
    List<dynamic> data,
    List<TranslationModel> models, {
    Language? sourceLang,
    Set<String>? safeNames,
  }) {
    for (var model in data) {
      final String id = model['id'] as String? ?? '';
      final namePart = id.split('/').last;
      final lowerName = namePart.toLowerCase();
      final parts = lowerName.split('-');
      final List<dynamic> siblings = model['siblings'] ?? [];
      final bool isXenova = id.startsWith('Xenova/');

      // 1. Strict weight check: must have model.safetensors (Xenova models resolve weights via HF PRs/mirrors)
      final bool hasSafetensors =
          siblings.any((s) => s['rfilename'] == 'model.safetensors');
      if (!hasSafetensors && !isXenova) continue;

      // 2. Strict fast tokenizer check: must have tokenizer.json or confirmed Xenova counterpart
      final bool hasDirectTokenizer = siblings.any(
        (s) =>
            s['rfilename'] == 'tokenizer.json' ||
            s['rfilename'] == 'tokenizer-enc.json',
      );
      final bool hasXenovaFallback =
          safeNames != null && safeNames.contains(lowerName);

      if (!hasDirectTokenizer && !hasXenovaFallback && !isXenova) {
        // Rust Marian Candle strictly requires Hugging Face tokenizer.json.
        // Raw SentencePiece .spm files without tokenizer.json cannot be loaded.
        continue;
      }

      // 3. Filter out oversized or tc-big models (Marian tc-big has 232M params and custom arch)
      final baseModel =
          (model['cardData']?['base_model'] as String?)?.toLowerCase() ?? '';
      final tags = (model['tags'] as List<dynamic>?)
              ?.map((t) => t.toString().toLowerCase())
              .toList() ??
          [];
      if (lowerName.contains('tc-big') ||
          baseModel.contains('tc-big') ||
          tags.any((t) => t.contains('tc-big'))) {
        continue;
      }

      // If safetensors metadata is present, restrict to standard Marian size (<120M params)
      final totalParams = model['safetensors']?['total'] as num?;
      if (totalParams != null && totalParams > 120000000) {
        continue;
      }

      // 4. Language pair parsing
      if (parts.length >= 4 && parts[0] == 'opus' && parts[1] == 'mt') {
        final targetIso = parts.last;
        final srcIso = parts[parts.length - 2];

        final actualSourceLang = sourceLang ?? _getLanguageByIso(srcIso);
        final targetLang = _getLanguageByIso(targetIso);

        if (actualSourceLang != null && targetLang != null) {
          if (!models.any((m) => m.modelId == id)) {
            models.add(
              TranslationModel(
                sourceLang: actualSourceLang,
                targetLang: targetLang,
                modelId: id,
                qualityHint: id.toLowerCase().contains('opus-mt') ? 'OPUS' : null,
              ),
            );
          }
        }
      } else if (parts.length >= 2) {
        // Fallback for non-opus-mt naming, e.g. "doubleggg/traductor_fr_es"
        final targetIso = parts.last;
        final srcIso = parts[parts.length - 2];

        final actualSourceLang = sourceLang ?? _getLanguageByIso(srcIso);
        final targetLang = _getLanguageByIso(targetIso);

        if (actualSourceLang != null && targetLang != null) {
          if (!models.any((m) => m.modelId == id)) {
            models.add(
              TranslationModel(
                sourceLang: actualSourceLang,
                targetLang: targetLang,
                modelId: id,
                qualityHint: id.toLowerCase().contains('opus-mt') ? 'OPUS' : null,
              ),
            );
          }
        }
      }
    }
  }

  Language? _getLanguageByIso(String iso) {
    final code = iso.toLowerCase();
    try {
      return Languages.defaultLanguages.firstWhere(
        (l) => l.localeIntl.locale.languageCode.toLowerCase() == code,
      );
    } catch (_) {
      return africanLanguageByIso(code);
    }
  }

  Future<Directory> modelDirectory(TranslationModel model) async {
    final docs = await getApplicationDocumentsDirectory();
    final String baseDir =
        Platform.isWindows ? 'Malinali_do_not_delete/marian_models' : 'marian_models';
    return Directory(
      p.join(docs.path, baseDir, model.modelId.replaceAll('/', '_')),
    );
  }

  Future<bool> isModelDownloaded(TranslationModel model) async {
    if (model.isAsset) return true;
    try {
      final modelDir = await modelDirectory(model);
      if (!await modelDir.exists()) return false;

      if (model.isOnnx) {
        final mergedFile = File(
          p.join(modelDir.path, kMarianOnnxMergedDecoderFile),
        );
        final hasMerged =
            await mergedFile.exists() && await mergedFile.length() > 0;
        // Official malinali-app ONNX packs ship decoder_model_merged.onnx
        // (UINT8); require it so devices with legacy FP32 3-file caches upgrade.
        if (model.modelId.startsWith('malinali-app/') && !hasMerged) {
          return false;
        }
        for (final name in kMarianOnnxRequiredFiles) {
          if (hasMerged &&
              (name == 'decoder_model.onnx' ||
                  name == 'decoder_with_past_model.onnx')) {
            continue;
          }
          final file = File(p.join(modelDir.path, name));
          if (!await file.exists() || await file.length() == 0) return false;
        }
        return true;
      }
      
      final mainFile = File(p.join(modelDir.path, 'model.safetensors'));
      if (!await mainFile.exists() || await mainFile.length() == 0) return false;
      
      final configFile = File(p.join(modelDir.path, 'config.json'));
      if (!await configFile.exists() || await configFile.length() == 0) return false;

      // Check for at least one tokenizer file
      final tokenizer = File(p.join(modelDir.path, 'tokenizer.json'));
      final tokenizerEnc = File(p.join(modelDir.path, 'tokenizer-enc.json'));
      final tokenizerDec = File(p.join(modelDir.path, 'tokenizer-dec.json'));
      
      final hasTokenizer = (await tokenizer.exists() && await tokenizer.length() > 0) ||
                           ((await tokenizerEnc.exists() && await tokenizerEnc.length() > 0) &&
                            (await tokenizerDec.exists() && await tokenizerDec.length() > 0));
      
      return hasTokenizer;
    } catch (_) {
      return false;
    }
  }

  /// Download model files if not already cached.
  Future<Directory> downloadModel(
    TranslationModel model, {
    void Function(int received, int total)? onProgress,
  }) async {
    if (model.isAsset) {
      throw ArgumentError('Cannot download an asset-based model.');
    }

    final modelDir = await modelDirectory(model);

    if (!await modelDir.exists()) {
      await modelDir.create(recursive: true);
    }

    if (model.isOnnx) {
      return _downloadOnnxPack(model, modelDir, onProgress: onProgress);
    }

    // 1. Core weights and config
    final coreFiles = ['config.json', 'model.safetensors'];
    for (final filename in coreFiles) {
      try {
        await _downloadOneFile(
          model.modelId,
          modelDir,
          filename,
          requiresAuth: model.requiresAuth,
          authToken: model.authToken,
          onProgress: filename == 'model.safetensors' ? onProgress : null,
        );
      } on DioException catch (e) {
        if (e.response?.statusCode == 404 && filename == 'model.safetensors') {
          final bool downloaded = await _downloadSafetensorsWithFallbacks(
            model,
            modelDir,
            onProgress: onProgress,
          );
          if (!downloaded) {
            throw Exception(
              'Le modèle n\'a pas pu être téléchargé (poids safetensors introuvables).',
            );
          }
        } else {
          rethrow;
        }
      }
    }

    // 2. Tokenizers — Helsinki / Xenova / Malinali-app fallbacks
    final isOpusMt = model.modelId.toLowerCase().contains('opus-mt-') || 
                     model.modelId.contains('_tiny_');
    if (isOpusMt && !model.requiresAuth) {
      final namePart = model.modelId.split('/').last;
      final fallbacks = [
        'Xenova/$namePart',
        'malinali-app/$namePart',
      ];
      
      for (final repoId in fallbacks) {
        for (final filename in ['tokenizer.json', 'tokenizer-enc.json', 'tokenizer-dec.json']) {
          try {
            await _downloadOneFile(repoId.toLowerCase(), modelDir, filename);
            // If we found a tokenizer.json, we might still need -enc/-dec if it's a dual tokenizer repo,
            // but usually Xenova/Malinali-app provide what's needed.
            return modelDir;
          } catch (_) {}
        }
      }
      for (final filename in ['tokenizer.json', 'tokenizer-enc.json']) {
        try {
          await _downloadOneFile(model.modelId, modelDir, filename);
          return modelDir;
        } catch (_) {}
      }
    }

    // Dual-tokenizer Candle pack (e.g. flutter-painter/french-fula): need BOTH enc and dec.
    final dualMissing = <String>[];
    for (final filename in ['tokenizer-enc.json', 'tokenizer-dec.json']) {
      try {
        await _downloadOneFile(
          model.modelId,
          modelDir,
          filename,
          requiresAuth: model.requiresAuth,
          authToken: model.authToken,
        );
      } catch (_) {
        dualMissing.add(filename);
      }
    }
    if (dualMissing.isEmpty) {
      return modelDir;
    }

    try {
      await _downloadOneFile(
        model.modelId,
        modelDir,
        'tokenizer.json',
        requiresAuth: model.requiresAuth,
        authToken: model.authToken,
      );
      return modelDir;
    } catch (_) {}

    throw Exception(
      'Aucun tokenizer JSON pour ${model.modelId}. '
      'Les dépôts Helsinki bruts (source.spm) nécessitent une conversion '
      '(scripts/convert_tokenizer.py) ou un miroir Xenova. '
      'Manquant: ${dualMissing.join(', ')}',
    );
  }

  /// Helsinki / Xenova weights: try the repo itself, then SFconvertbot PR refs.
  Future<bool> _downloadSafetensorsWithFallbacks(
    TranslationModel model,
    Directory modelDir, {
    void Function(int received, int total)? onProgress,
  }) async {
    final candidates = <String>[];
    if (model.modelId.startsWith('Xenova/')) {
      candidates.add('Helsinki-NLP/${model.modelId.split('/').last}');
    }
    if (model.modelId.startsWith('Helsinki-NLP/')) {
      candidates.add(model.modelId);
    }
    // Always try Helsinki twin when the id looks like opus-mt-*.
    final namePart = model.modelId.split('/').last;
    if (namePart.toLowerCase().startsWith('opus-mt-')) {
      final helsinkiId = 'Helsinki-NLP/$namePart';
      if (!candidates.contains(helsinkiId)) {
        candidates.add(helsinkiId);
      }
    }

    for (final repoId in candidates) {
      try {
        await _downloadOneFile(
          repoId,
          modelDir,
          'model.safetensors',
          onProgress: onProgress,
        );
        return true;
      } catch (_) {}
      for (final pr in ['refs%2Fpr%2F1', 'refs%2Fpr%2F2', 'refs%2Fpr%2F3']) {
        try {
          await _downloadOneFile(
            repoId,
            modelDir,
            'model.safetensors',
            revision: pr,
            onProgress: onProgress,
          );
          return true;
        } catch (_) {}
      }
    }
    return false;
  }

  Future<Directory> _downloadOnnxPack(
    TranslationModel model,
    Directory modelDir, {
    void Function(int received, int total)? onProgress,
  }) async {
    final mergedFile = File(p.join(modelDir.path, kMarianOnnxMergedDecoderFile));
    final hadMergedBefore =
        await mergedFile.exists() && await mergedFile.length() > 0;
    bool hasMerged = hadMergedBefore;
    try {
      await _downloadOneFile(
        model.modelId,
        modelDir,
        kMarianOnnxMergedDecoderFile,
        requiresAuth: model.requiresAuth,
        authToken: model.authToken,
        onProgress: onProgress,
      );
      hasMerged = true;
    } on DioException catch (e) {
      if (e.response?.statusCode != 404) rethrow;
    }

    // If we just upgraded a legacy FP32 3-file directory to merged UINT8,
    // remove the old FP32 encoder and split decoders so encoder_model.onnx
    // is refreshed to UINT8 and ~700 Mo of split decoders are reclaimed.
    if (hasMerged && !hadMergedBefore) {
      for (final legacy in const [
        'encoder_model.onnx',
        'decoder_model.onnx',
        'decoder_with_past_model.onnx',
      ]) {
        final f = File(p.join(modelDir.path, legacy));
        if (await f.exists()) {
          try {
            await f.delete();
          } catch (_) {}
        }
      }
    }

    for (final filename in kMarianOnnxRequiredFiles) {
      if (hasMerged &&
          (filename == 'decoder_model.onnx' ||
              filename == 'decoder_with_past_model.onnx')) {
        continue;
      }
      await _downloadOneFile(
        model.modelId,
        modelDir,
        filename,
        remoteFilename: _xenovaOnnxRemote(model, filename),
        requiresAuth: model.requiresAuth,
        authToken: model.authToken,
        onProgress: !hasMerged && filename == 'decoder_with_past_model.onnx'
            ? onProgress
            : null,
      );
    }
    return modelDir;
  }

  /// These Xenova repos store Optimum graphs in `onnx/`, not the repo root.
  String? _xenovaOnnxRemote(TranslationModel model, String filename) {
    if (!TranslationModel.xenovaOnnxLayoutIds.contains(model.modelId) ||
        !filename.endsWith('.onnx')) {
      return null;
    }
    return 'onnx/$filename';
  }

  Future<void> _downloadOneFile(
    String modelId,
    Directory modelDir,
    String filename, {
    String revision = 'main',
    String? remoteFilename,
    bool requiresAuth = false,
    String? authToken,
    void Function(int received, int total)? onProgress,
  }) async {
    final file = File(p.join(modelDir.path, filename));
    if (await file.exists() && await file.length() > 0) {
      if (filename == 'tokenizer.json') {
        await _cleanTokenizer(file);
      }
      return;
    }

    final remote = remoteFilename ?? filename;
    final url = 'https://huggingface.co/$modelId/resolve/$revision/$remote';
    String? bearer;
    if (authToken != null && authToken.trim().isNotEmpty) {
      bearer = authToken.trim();
    } else if (requiresAuth) {
      bearer = hfReadToken();
    }
    final options = Options(
      headers: bearer != null ? {'Authorization': 'Bearer $bearer'} : null,
    );
    try {
      await _dio.download(
        url,
        file.path,
        options: options,
        onReceiveProgress: onProgress,
      );
      if (filename == 'tokenizer.json') {
        await _cleanTokenizer(file);
      }
    } catch (e) {
      // If the download was interrupted, delete the partial file
      // to avoid thinking it's fully downloaded next time.
      if (await file.exists()) {
        try {
          await file.delete();
        } catch (_) {}
      }
      rethrow;
    }
  }

  Future<void> _cleanTokenizer(File file) async {
    try {
      final content = await file.readAsString();
      final Map<String, dynamic> data = jsonDecode(content);

      void cleanData(dynamic obj) {
        if (obj is Map) {
          final keysToRemove = [];
          for (final key in obj.keys) {
            if (obj[key] == null) {
              keysToRemove.add(key);
            } else if (key == 'normalizer' && obj[key] is Map && obj[key]['type'] == 'Precompiled' && obj[key]['precompiled_charsmap'] == null) {
              keysToRemove.add(key);
            } else {
              cleanData(obj[key]);
            }
          }
          for (final key in keysToRemove) {
            obj.remove(key);
          }
        } else if (obj is List) {
          for (final item in obj) {
            cleanData(item);
          }
        }
      }

      cleanData(data);
      await file.writeAsString(jsonEncode(data));
    } catch (e) {
      print('Error cleaning tokenizer JSON: $e');
    }
  }
}
