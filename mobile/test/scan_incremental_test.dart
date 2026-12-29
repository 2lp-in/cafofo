// Testes da varredura incremental (#162).
//
// O defeito que o #162 corrige: o handler aguardava consulta +
// hash de TUDO + pastas pra só então montar a galeria — numa
// biblioteca real, a tela ficava vazia atrás do "Escaneando..."
// por todo o passe.
//
// Estes testes exercitam o orquestrador (ScanRunner) na forma
// em que a tela o consome: emissão em LOTES à medida que cada
// etapa produz, relatório parcial nomeado durante o passe e
// relatório final fechando a conta — sem regressão nos erros
// nomeados do #151/#155/#159. As travessias de isolate usam
// injeção de fakes, EXCETO o teste das pastas, que roda pelo
// despacho de produção (scanFoldersInIsolate), como no #155.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:cafofo_mobile/models/media_item.dart';
import 'package:cafofo_mobile/services/media_store_service.dart';
import 'package:cafofo_mobile/services/media_scanner.dart';
import 'package:cafofo_mobile/services/scan_report.dart';
import 'package:cafofo_mobile/services/scan_runner.dart';
import 'package:cafofo_mobile/services/sync_queue_store.dart';

MediaStoreEntry entrada(String nome) => MediaStoreEntry(
      path: '/fake/$nome',
      name: nome,
      size: 3,
      modified: DateTime(2026, 12, 28),
      mimeType: 'image/jpeg',
      relativePath: 'DCIM/Camera/',
    );

MediaItem itemDe(String id, {DateTime? createdAt}) => MediaItem(
      id: id,
      filePath: '/fake/$id.jpg',
      fileName: '$id.jpg',
      fileSize: 3,
      createdAt: createdAt ?? DateTime(2026, 12, 28),
      sha256: id,
    );

/// Hasher falso: um item por entrada, id derivado do nome —
/// sem tocar em arquivo nem em isolate.
Future<MediaHashResult> hasherFalso(List<MediaStoreEntry> chunk) async {
  return MediaHashResult(
    chunk.map((e) => itemDe('id-${e.name}')).toList(),
    const [],
  );
}

void main() {
  group('ScanRunner — emissão em lotes', () {
    test('o hash anda em pedaços e os itens chegam antes do fim',
        () async {
      final entries = [
        entrada('a.jpg'),
        entrada('b.jpg'),
        entrada('c.jpg'),
        entrada('d.jpg'),
        entrada('e.jpg'),
      ];
      final runner = ScanRunner(
        queryEntries: () async => entries,
        hashChunk: hasherFalso,
        batchSize: 2,
      );

      final batches = await runner
          .run(useMediaStore: true, extraFolders: const [], desktopCandidates: const [])
          .toList();

      // 3 lotes de hash (2+2+1) + o lote final.
      expect(batches.length, 4);
      final parciais = batches.where((b) => !b.done).toList();
      expect(parciais, hasLength(3));
      // O primeiro lote já traz itens — a galeria não espera o
      // passe inteiro pra mostrar o primeiro item.
      expect(parciais.first.newItems, hasLength(2));
      expect(parciais.first.report.emAndamento, isTrue);
      expect(parciais.first.report.totalItems, 2);
      expect(parciais[1].report.totalItems, 4);
      // Acumulado dos lotes = o total, sem duplicar.
      final todos =
          batches.expand((b) => b.newItems).map((i) => i.id).toList();
      expect(todos, hasLength(5));
      expect(todos.toSet(), hasLength(5));
      // O lote final fecha a conta no formato do #151.
      final ultimo = batches.last;
      expect(ultimo.done, isTrue);
      expect(ultimo.newItems, isEmpty);
      expect(ultimo.report.emAndamento, isFalse);
      expect(ultimo.report.mediaStoreCount, 5);
      expect(ultimo.report.totalItems, 5);
      expect(ultimo.report.resumo, contains('Varredura: 5 itens encontrados'));
    });

    test('relatório parcial diz "em andamento" com a contagem até agora',
        () async {
      final runner = ScanRunner(
        queryEntries: () async => [entrada('a.jpg')],
        hashChunk: hasherFalso,
      );
      final batches = await runner
          .run(useMediaStore: true, extraFolders: const [], desktopCandidates: const [])
          .toList();
      final parcial = batches.firstWhere((b) => !b.done);
      expect(parcial.report.resumo, contains('Varredura em andamento'));
      expect(parcial.report.resumo, contains('1 item até agora'));
    });

    test('o mesmo item vindo do MediaStore e de pasta sai uma vez só',
        () async {
      final runner = ScanRunner(
        queryEntries: () async => [entrada('a.jpg')],
        hashChunk: hasherFalso,
        scanFolders: (folders) async => FolderScanResult(
          [itemDe('id-a.jpg'), itemDe('id-pasta')],
          const [],
        ),
      );
      final batches = await runner
          .run(
            useMediaStore: true,
            extraFolders: const ['/pasta'],
            desktopCandidates: const [],
          )
          .toList();
      final ids = batches.expand((b) => b.newItems).map((i) => i.id).toList();
      expect(ids, containsAll(<String>['id-a.jpg', 'id-pasta']));
      expect(ids.toSet(), hasLength(ids.length));
      final ultimo = batches.last;
      // As contagens do relatório são as das fontes (antes da
      // dedup da tela, como no #151); a emissão é que deduplica.
      expect(ultimo.report.mediaStoreCount, 1);
      expect(ultimo.report.folderCount, 2);
    });

    test('erro da consulta ao MediaStore é nomeado e as pastas andam',
        () async {
      final runner = ScanRunner(
        queryEntries: () async => throw Exception('canal caiu'),
        hashChunk: hasherFalso,
        scanFolders: (folders) async =>
            FolderScanResult([itemDe('id-pasta')], const []),
      );
      final batches = await runner
          .run(
            useMediaStore: true,
            extraFolders: const ['/pasta'],
            desktopCandidates: const [],
          )
          .toList();
      final ultimo = batches.last;
      expect(ultimo.done, isTrue);
      expect(ultimo.report.mediaStoreError, contains('canal caiu'));
      expect(ultimo.report.resumo, contains('ERR_SCAN_MEDIASTORE'));
      expect(ultimo.report.folderCount, 1);
      final ids = batches.expand((b) => b.newItems).map((i) => i.id).toList();
      expect(ids, ['id-pasta']);
    });

    test('erro de hash no meio preserva os pedaços já entregues', () async {
      var chamadas = 0;
      Future<MediaHashResult> hasherQuebrado(
          List<MediaStoreEntry> chunk) async {
        chamadas++;
        if (chamadas == 2) throw Exception('arquivo sumiu');
        return hasherFalso(chunk);
      }

      final runner = ScanRunner(
        queryEntries: () async =>
            [entrada('a.jpg'), entrada('b.jpg'), entrada('c.jpg')],
        hashChunk: hasherQuebrado,
        batchSize: 2,
      );
      final batches = await runner
          .run(useMediaStore: true, extraFolders: const [], desktopCandidates: const [])
          .toList();
      final ultimo = batches.last;
      // O primeiro pedaço (2 itens) entrou; o relatório final
      // nomeia o erro e conta só o que hasheou.
      final ids = batches.expand((b) => b.newItems).map((i) => i.id).toList();
      expect(ids, hasLength(2));
      expect(ultimo.report.mediaStoreCount, 2);
      expect(ultimo.report.mediaStoreError, contains('arquivo sumiu'));
      expect(ultimo.report.resumo, contains('ERR_SCAN_MEDIASTORE'));
    });

    test('falha de pasta entra no parcial e no relatório final', () async {
      const falha = ScanFolderFailure(
        '/pasta-x',
        'ERR_SCAN_PASTA_INACESSIVEL: /pasta-x (pasta não existe)',
      );
      final runner = ScanRunner(
        queryEntries: () async => const [],
        hashChunk: hasherFalso,
        scanFolders: (folders) async =>
            const FolderScanResult([], [falha]),
      );
      final batches = await runner
          .run(
            useMediaStore: true,
            extraFolders: const ['/pasta-x'],
            desktopCandidates: const [],
          )
          .toList();
      final parcial = batches.firstWhere((b) => !b.done);
      expect(parcial.report.folderFailures, hasLength(1));
      expect(
        parcial.report.resumo,
        contains('ERR_SCAN_PASTA_INACESSIVEL'),
      );
      final ultimo = batches.last;
      expect(ultimo.report.folderFailures, hasLength(1));
      expect(ultimo.report.resumo, contains('ERR_SCAN_PASTA_INACESSIVEL'));
    });

    test('caminho desktop emite um lote e fecha', () async {
      final runner = ScanRunner(
        queryEntries: () async => const [],
        hashChunk: hasherFalso,
        scanDesktop: (candidates) async => [itemDe('id-desk')],
      );
      final batches = await runner
          .run(
            useMediaStore: false,
            extraFolders: const [],
            desktopCandidates: const ['/home/x/Pictures'],
          )
          .toList();
      expect(batches, hasLength(2));
      expect(batches.first.newItems.single.id, 'id-desk');
      expect(batches.last.done, isTrue);
      expect(batches.last.report.mediaStoreCount, 1);
    });
  });

  group('ScanRunner — pastas pelo despacho de produção', () {
    test('um lote por pasta, com os arquivos reais', () async {
      final pastaA = await Directory.systemTemp.createTemp('cafofo_162_a_');
      final pastaB = await Directory.systemTemp.createTemp('cafofo_162_b_');
      addTearDown(() => pastaA.delete(recursive: true));
      addTearDown(() => pastaB.delete(recursive: true));
      await File('${pastaA.path}/um.jpg').writeAsBytes([1, 2, 3]);
      await File('${pastaB.path}/dois.jpg').writeAsBytes([4, 5, 6]);

      // Sem injeção de scanFolders: o runner usa o despacho de
      // produção (scanFoldersInIsolate), na forma da tela.
      final runner = ScanRunner(
        queryEntries: () async => const [],
        hashChunk: hasherFalso,
      );
      final batches = await runner
          .run(
            useMediaStore: true,
            extraFolders: [pastaA.path, pastaB.path],
            desktopCandidates: const [],
          )
          .toList();

      final parciais = batches.where((b) => !b.done).toList();
      expect(parciais, hasLength(2));
      expect(parciais[0].newItems.single.fileName, 'um.jpg');
      expect(parciais[1].newItems.single.fileName, 'dois.jpg');
      final ultimo = batches.last;
      expect(ultimo.done, isTrue);
      expect(ultimo.report.folderCount, 2);
      expect(ultimo.report.totalItems, 2);
    });
  });

  group('merge parcial da fila (mergeBatch)', () {
    test('lote entra sem derrubar quem a varredura não alcançou', () {
      final conhecido = itemDe('id-a', createdAt: DateTime(2026, 12, 20))
        ..syncStatus = SyncStatus.synced
        ..favorite = true;
      final aindaNaoAlcancado =
          itemDe('id-b', createdAt: DateTime(2026, 12, 21));
      final current = [conhecido, aindaNaoAlcancado];

      final revisitado = itemDe('id-a', createdAt: DateTime(2026, 12, 20));
      final novo = itemDe('id-c', createdAt: DateTime(2026, 12, 22));
      final merged = SyncQueueStore.mergeBatch(
        current: current,
        batch: [revisitado, novo],
      );

      expect(merged, hasLength(3));
      final a = merged.firstWhere((i) => i.id == 'id-a');
      // Status e favorito do item conhecido sobrevivem ao lote.
      expect(a.syncStatus, SyncStatus.synced);
      expect(a.favorite, isTrue);
      // Quem não estava no lote continua na lista.
      expect(merged.map((i) => i.id), contains('id-b'));
      expect(merged.map((i) => i.id), contains('id-c'));
      // Ordenado do mais recente pro mais antigo, como sempre.
      expect(merged.first.id, 'id-c');
    });

    test('erro nomeado do item conhecido sobrevive ao lote', () {
      final conhecido = itemDe('id-a')
        ..syncStatus = SyncStatus.failed
        ..lastError = 'ERR_DAV_PUT_409';
      final merged = SyncQueueStore.mergeBatch(
        current: [conhecido],
        batch: [itemDe('id-a')],
      );
      expect(merged.single.syncStatus, SyncStatus.failed);
      expect(merged.single.lastError, 'ERR_DAV_PUT_409');
    });
  });

  group('relatório parcial (ScanReport.emAndamento)', () {
    test('resumo parcial nomeia o erro do MediaStore já no passe', () {
      const report = ScanReport(
        permissionGranted: true,
        mediaStoreCount: 0,
        folderCount: 0,
        mediaStoreError: 'canal caiu',
        emAndamento: true,
      );
      expect(report.resumo, contains('Varredura em andamento'));
      expect(report.resumo, contains('ERR_SCAN_MEDIASTORE'));
      expect(report.hasProblems, isTrue);
    });

    test('relatório final não muda de formato (#151)', () {
      const report = ScanReport(
        permissionGranted: true,
        mediaStoreCount: 3,
        folderCount: 1,
      );
      expect(report.emAndamento, isFalse);
      expect(
        report.resumo,
        'Varredura: 4 itens encontrados (3 do aparelho, 1 de pastas '
        'incluídas).',
      );
    });
  });
}
