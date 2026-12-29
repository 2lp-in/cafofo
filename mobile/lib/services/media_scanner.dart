import 'dart:io';
import 'dart:isolate';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import '../models/media_item.dart';
import 'scan_report.dart';

/// Resultado da varredura das pastas incluídas (#151): os
/// itens achados e as falhas nomeadas — pasta que não se lê
/// vira entrada aqui, nunca um branco silencioso.
class FolderScanResult {
  final List<MediaItem> items;
  final List<ScanFolderFailure> failures;

  const FolderScanResult(this.items, this.failures);
}

class MediaScanner {
  static const Set<String> supportedExtensions = {
    '.jpg',
    '.jpeg',
    '.png',
    '.webp',
    '.gif',
    '.mp4',
    '.mov',
    '.mkv',
  };

  const MediaScanner();

  /// Detecta a procedência/pasta de origem a partir do caminho do arquivo.
  static String detectSource(String fullPath) {
    final lower = fullPath.toLowerCase();
    if (lower.contains('whatsapp') || lower.contains('com.whatsapp')) {
      return 'WhatsApp';
      // Screenshot ANTES de câmera/DCIM (#151): a pasta de
      // screenshots mora DENTRO de DCIM (DCIM/Screenshots) —
      // checar 'dcim' primeiro classificava toda screenshot
      // como Camera e o filtro Screenshots nascia vazio.
    } else if (lower.contains('screenshot')) {
      return 'Screenshots';
    } else if (lower.contains('camera') ||
        lower.contains('dcim') ||
        lower.contains('100andro')) {
      return 'Camera';
    } else if (lower.contains('telegram')) {
      return 'Telegram';
    } else if (lower.contains('download')) {
      return 'Download';
    } else if (lower.contains('instagram')) {
      return 'Instagram';
    }
    return 'Outros';
  }

  /// Varre os diretórios candidatos que existirem e junta os
  /// itens. Pensada pra rodar inteira num isolate separado
  /// (`Isolate.run` no main): é trabalho pesado de IO + hash e
  /// NÃO pode rodar na thread de UI (#97, sintoma do ANR).
  Future<List<MediaItem>> scanAll(List<String> directoryPaths) async {
    final all = <MediaItem>[];
    for (final dirPath in directoryPaths) {
      try {
        final dir = Directory(dirPath);
        if (!await dir.exists()) continue;
        all.addAll(await scanDirectory(dirPath));
      } catch (_) {
        // Diretório inacessível não derruba a varredura inteira.
      }
    }
    all.sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return all;
  }

  /// Varre um diretório do dispositivo por fotos e vídeos compatíveis.
  Future<List<MediaItem>> scanDirectory(
    String directoryPath, {
    bool recursive = false,
  }) async {
    final dir = Directory(directoryPath);
    if (!await dir.exists()) {
      return [];
    }

    final items = <MediaItem>[];

    await for (final entity
        in dir.list(recursive: recursive, followLinks: false)) {
      if (entity is! File) continue;

      final ext = p.extension(entity.path).toLowerCase();
      if (!supportedExtensions.contains(ext)) continue;

      try {
        final stat = await entity.stat();
        // Hash por stream (#97): o arquivo inteiro em memória pra
        // hashear custava RAM proporcional ao maior vídeo e
        // segundos de CPU; o digest sai do fluxo de leitura.
        final digest = await sha256.bind(entity.openRead()).single;
        final hash = digest.toString();
        final name = p.basename(entity.path);
        final source = detectSource(entity.path);
        final relPath = p.relative(entity.path, from: directoryPath);

        items.add(
          MediaItem(
            id: hash,
            filePath: entity.path,
            fileName: name,
            fileSize: stat.size,
            createdAt: stat.modified,
            sha256: hash,
            source: source,
            originalRelativePath: relPath,
            syncStatus: SyncStatus.pending,
          ),
        );
      } catch (_) {
        // Ignora arquivos bloqueados ou corrompidos
      }
    }

    // Ordena do mais recente para o mais antigo
    items.sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return items;
  }

  /// Varre as pastas incluídas pela pessoa (#151), **com
  /// subpastas**, e devolve itens + falhas nomeadas. A origem
  /// do item é a do caminho, quando reconhecível; senão, o
  /// nome da pasta incluída — é ela que a pessoa escolheu.
  Future<FolderScanResult> scanFoldersDetailed(
      List<String> directoryPaths) async {
    final all = <MediaItem>[];
    final failures = <ScanFolderFailure>[];
    for (final dirPath in directoryPaths) {
      final dir = Directory(dirPath);
      if (!await dir.exists()) {
        failures.add(ScanFolderFailure(
          dirPath,
          'ERR_SCAN_PASTA_INACESSIVEL: $dirPath (pasta não existe)',
        ));
        continue;
      }
      final fallbackSource = p.basename(dirPath);
      try {
        await for (final entity
            in dir.list(recursive: true, followLinks: false)) {
          if (entity is! File) continue;
          final ext = p.extension(entity.path).toLowerCase();
          if (!supportedExtensions.contains(ext)) continue;
          try {
            final stat = await entity.stat();
            final digest = await sha256.bind(entity.openRead()).single;
            final hash = digest.toString();
            var source = detectSource(entity.path);
            if (source == 'Outros') source = fallbackSource;
            all.add(
              MediaItem(
                id: hash,
                filePath: entity.path,
                fileName: p.basename(entity.path),
                fileSize: stat.size,
                createdAt: stat.modified,
                sha256: hash,
                source: source,
                originalRelativePath: p.relative(entity.path, from: dirPath),
                syncStatus: SyncStatus.pending,
              ),
            );
          } catch (e) {
            failures.add(ScanFolderFailure(
              entity.path,
              'ERR_SCAN_ARQUIVO_ILEGIVEL: ${entity.path} ($e)',
            ));
          }
        }
      } catch (e) {
        failures.add(ScanFolderFailure(
          dirPath,
          'ERR_SCAN_PASTA_INACESSIVEL: $dirPath ($e)',
        ));
      }
    }
    all.sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return FolderScanResult(all, failures);
  }
}

/// Despacha a varredura das pastas incluídas pra outro
/// isolate (#155). A closure captura só a cópia da lista —
/// valor enviável. Quem chama (a tela) NÃO pode referenciar
/// os próprios campos dentro da closure: o objeto da tela não
/// atravessa isolates e o `Isolate.run` lançava na largada,
/// matando o scan em silêncio antes do relatório.
Future<FolderScanResult> scanFoldersInIsolate(List<String> folders) {
  final captured = List<String>.of(folders);
  return Isolate.run(
    () => const MediaScanner().scanFoldersDetailed(captured),
  );
}

/// Despacha a varredura de diretórios do desktop pra outro
/// isolate (#162). É o terceiro despacho de topo do scan, no
/// mesmo molde dos #155/#159: a closure captura só a cópia da
/// lista de candidatos — quem orquestra (o `ScanRunner`) nunca
/// monta closure de isolate com estado próprio.
Future<List<MediaItem>> scanDesktopDirsInIsolate(List<String> candidates) {
  final captured = List<String>.of(candidates);
  return Isolate.run(
    () => const MediaScanner().scanAll(captured),
  );
}
