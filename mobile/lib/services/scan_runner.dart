import '../models/media_item.dart';
import 'media_scanner.dart';
import 'media_store_service.dart';
import 'scan_report.dart';

/// Um lote da varredura incremental (#162): itens novos que
/// uma etapa acabou de produzir, o relatório como está neste
/// instante (parcial, `emAndamento`, enquanto `done` é falso)
/// e — no lote final, `done` — o relatório fechado do passe
/// inteiro, sem itens novos (eles já saíram nos lotes).
class ScanBatch {
  final List<MediaItem> newItems;
  final ScanReport report;
  final bool done;

  const ScanBatch({
    required this.newItems,
    required this.report,
    required this.done,
  });
}

/// Orquestrador da varredura incremental (#162). Mora em
/// serviço, não na tela: a tela só consome o fluxo de lotes e
/// aplica cada um (merge parcial, relatório parcial, persiste)
/// — quem decide a ordem das etapas e monta os relatórios é
/// aqui.
///
/// O trabalho pesado NÃO roda neste isolate: cada travessia
/// continua sendo a função de topo de sempre
/// (`hashMediaStoreInIsolate`, `scanFoldersInIsolate`,
/// `scanDesktopDirsInIsolate`), que copia os dados pra local
/// antes de despachar — a guarda dos #155/#159 vale inteira,
/// nenhuma closure nascida aqui ou na tela cruza isolate com
/// estado capturado. Os passos são injetáveis pra teste; sem
/// injeção, valem os despachos de produção.
///
/// Ordem do passe: MediaStore em pedaços (um lote por pedaço
/// de hash) ou, fora do Android, a varredura de diretórios
/// num lote só; depois um lote por pasta incluída; por fim o
/// lote final (`done`), que fecha o relatório. Erro de um
/// passo é nomeado no relatório e o passe segue (consulta do
/// MediaStore que falha não impede as pastas — #151); erro
/// que LANÇA fora dos passos nomeados propaga pelo fluxo e
/// quem consome fecha com `ERR_SCAN_INESPERADO` (item 7 do
/// contrato), sem merge final.
class ScanRunner {
  final Future<List<MediaStoreEntry>> Function() _queryEntries;
  final Future<MediaHashResult> Function(List<MediaStoreEntry>) _hashChunk;
  final Future<FolderScanResult> Function(List<String>) _scanFolders;
  final Future<List<MediaItem>> Function(List<String>) _scanDesktop;

  /// Quantas entradas do MediaStore entram em cada pedaço de
  /// hash — é o tamanho do lote que a galeria recebe de cada
  /// vez no caminho do aparelho.
  final int batchSize;

  ScanRunner({
    required Future<List<MediaStoreEntry>> Function() queryEntries,
    required Future<MediaHashResult> Function(List<MediaStoreEntry>) hashChunk,
    Future<FolderScanResult> Function(List<String>)? scanFolders,
    Future<List<MediaItem>> Function(List<String>)? scanDesktop,
    this.batchSize = 40,
  })  : _queryEntries = queryEntries,
        _hashChunk = hashChunk,
        _scanFolders = scanFolders ?? scanFoldersInIsolate,
        _scanDesktop = scanDesktop ?? scanDesktopDirsInIsolate;

  Stream<ScanBatch> run({
    required bool useMediaStore,
    required List<String> extraFolders,
    required List<String> desktopCandidates,
  }) async* {
    final emittedIds = <String>{};
    var mediaStoreCount = 0;
    var folderCount = 0;
    final folderFailures = <ScanFolderFailure>[];
    final unreadablePaths = <String>[];
    String? mediaStoreError;

    ScanReport report({required bool parcial}) => ScanReport(
          permissionGranted: true,
          mediaStoreCount: mediaStoreCount,
          folderCount: folderCount,
          folderFailures: List.of(folderFailures),
          unreadablePaths: List.of(unreadablePaths),
          mediaStoreError: mediaStoreError,
          emAndamento: parcial,
        );

    // Deduplica por hash entre fontes: o mesmo arquivo pode
    // vir do MediaStore e de uma pasta incluída — sai uma
    // vez só, no primeiro lote que o trouxer. As contagens
    // do relatório são as das fontes, antes da dedup, como
    // no #151.
    List<MediaItem> novos(List<MediaItem> items) =>
        items.where((item) => emittedIds.add(item.id)).toList();

    if (useMediaStore) {
      List<MediaStoreEntry> entries = const [];
      try {
        entries = await _queryEntries();
      } catch (e) {
        mediaStoreError = '$e';
      }
      if (mediaStoreError == null) {
        for (var start = 0; start < entries.length; start += batchSize) {
          final end = start + batchSize > entries.length
              ? entries.length
              : start + batchSize;
          MediaHashResult hashed;
          try {
            hashed = await _hashChunk(entries.sublist(start, end));
          } catch (e) {
            // O pedaço que quebrou não apaga os anteriores:
            // o erro é nomeado e o passe segue pras pastas
            // com o que já hasheou.
            mediaStoreError = '$e';
            break;
          }
          mediaStoreCount += hashed.items.length;
          unreadablePaths.addAll(hashed.unreadablePaths);
          yield ScanBatch(
            newItems: novos(hashed.items),
            report: report(parcial: true),
            done: false,
          );
        }
      }
    } else {
      final fromDirs = await _scanDesktop(desktopCandidates);
      mediaStoreCount += fromDirs.length;
      yield ScanBatch(
        newItems: novos(fromDirs),
        report: report(parcial: true),
        done: false,
      );
    }

    // Um lote por pasta incluída: a pasta que a pessoa acabou
    // de incluir aparece na galeria quando a etapa dela
    // fecha, sem esperar as seguintes.
    for (final folder in extraFolders) {
      final result = await _scanFolders([folder]);
      folderCount += result.items.length;
      folderFailures.addAll(result.failures);
      yield ScanBatch(
        newItems: novos(result.items),
        report: report(parcial: true),
        done: false,
      );
    }

    yield ScanBatch(
      newItems: const [],
      report: report(parcial: false),
      done: true,
    );
  }
}
