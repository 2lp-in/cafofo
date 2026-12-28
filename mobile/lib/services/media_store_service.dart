import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../models/media_item.dart';
import 'media_scanner.dart';

/// Um item do MediaStore do Android, como o canal nativo
/// devolve: metadados, sem hash — o hash é calculado do
/// arquivo, por stream, como sempre (#151).
class MediaStoreEntry {
  final String path;
  final String name;
  final int size;
  final DateTime modified;
  final String mimeType;
  final String relativePath;

  const MediaStoreEntry({
    required this.path,
    required this.name,
    required this.size,
    required this.modified,
    required this.mimeType,
    required this.relativePath,
  });

  /// A origem sai do caminho relativo (DCIM/Camera/,
  /// Pictures/WhatsApp Images/, …) com o detector de sempre.
  String get source =>
      MediaScanner.detectSource(relativePath.isNotEmpty ? relativePath : path);

  /// Mapa do canal → entrada; `null` quando a extensão está
  /// fora do suporte do app (o MediaStore lista tudo, inclusive
  /// PDF e documento — a timeline é de foto e vídeo).
  static MediaStoreEntry? fromMap(Map<dynamic, dynamic> map) {
    final path = map['path'] as String? ?? '';
    final name = map['name'] as String? ?? '';
    if (path.isEmpty || name.isEmpty) return null;
    final ext = p.extension(name).toLowerCase();
    if (!MediaScanner.supportedExtensions.contains(ext)) return null;
    final modifiedMs = (map['modified'] as num?)?.toInt() ?? 0;
    return MediaStoreEntry(
      path: path,
      name: name,
      size: (map['size'] as num?)?.toInt() ?? 0,
      modified: DateTime.fromMillisecondsSinceEpoch(modifiedMs),
      mimeType: map['mime'] as String? ?? '',
      relativePath: map['relativePath'] as String? ?? '',
    );
  }
}

/// Resultado do hash das entradas do MediaStore: os itens
/// prontos pra fila e os caminhos que não puderam ser lidos
/// (nomeados, nunca engolidos — #151).
class MediaHashResult {
  final List<MediaItem> items;
  final List<String> unreadablePaths;

  const MediaHashResult(this.items, this.unreadablePaths);
}

/// Consulta ao MediaStore via canal nativo
/// (`in.twolp.cafofo/mediastore`, MainActivity). Fora do
/// Android, a consulta devolve vazio — quem chama decide a
/// fonte (no desktop, a varredura de diretórios).
class MediaStoreService {
  static const MethodChannel _channel =
      MethodChannel('in.twolp.cafofo/mediastore');

  final Future<List<dynamic>> Function() _queryRaw;
  final bool _viaChannel;

  MediaStoreService({Future<List<dynamic>> Function()? queryRaw})
      : _queryRaw = queryRaw ?? _queryViaChannel,
        _viaChannel = queryRaw == null;

  static Future<List<dynamic>> _queryViaChannel() async {
    final raw = await _channel.invokeMethod<List<dynamic>>('queryMedia');
    return raw ?? const [];
  }

  Future<List<MediaStoreEntry>> queryEntries() async {
    if (!Platform.isAndroid && _viaChannel) {
      return const [];
    }
    final raw = await _queryRaw();
    return raw
        .whereType<Map<dynamic, dynamic>>()
        .map(MediaStoreEntry.fromMap)
        .whereType<MediaStoreEntry>()
        .toList();
  }

  /// Calcula o sha256 de cada entrada, por stream, e monta os
  /// itens da fila. Pensada pra rodar em isolate
  /// (`Isolate.run`), como a varredura de diretórios (#97).
  static Future<MediaHashResult> hashEntries(
      List<MediaStoreEntry> entries) async {
    final items = <MediaItem>[];
    final unreadable = <String>[];
    for (final entry in entries) {
      try {
        final file = File(entry.path);
        final digest = await sha256.bind(file.openRead()).single;
        final hash = digest.toString();
        final stat = await file.stat();
        items.add(
          MediaItem(
            id: hash,
            filePath: entry.path,
            fileName: entry.name,
            fileSize: stat.size,
            createdAt: entry.modified,
            sha256: hash,
            source: entry.source,
            originalRelativePath: entry.relativePath.isNotEmpty
                ? '${entry.relativePath}${entry.name}'
                : entry.name,
            syncStatus: SyncStatus.pending,
          ),
        );
      } catch (_) {
        // Arquivo sumiu entre a consulta e o hash, ou ficou
        // ilegível: entra no relatório pelo caminho, não some.
        unreadable.add(entry.path);
      }
    }
    items.sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return MediaHashResult(items, unreadable);
  }
}

/// Despacha o hash das entradas do MediaStore pra outro
/// isolate (#159). A closure captura só a cópia da lista —
/// valor enviável. Quem chama (a tela) NÃO pode despachar com
/// uma closure nascida no próprio método: o grafo capturado
/// alcança o `WidgetsFlutterBinding`, o Dart recusa a mensagem
/// ("object is unsendable") e o passo morria com
/// `ERR_SCAN_MEDIASTORE` antes de qualquer hash. O molde é o
/// de `scanFoldersInIsolate` do passo das pastas (#155).
Future<MediaHashResult> hashMediaStoreInIsolate(List<MediaStoreEntry> entries) {
  final captured = List<MediaStoreEntry>.of(entries);
  return Isolate.run(
    () => MediaStoreService.hashEntries(captured),
  );
}
