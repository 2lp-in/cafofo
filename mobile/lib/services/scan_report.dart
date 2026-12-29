/// Relatório nomeado de uma varredura (#151): o que o scan leu,
/// o que não alcançou e por quê. Branco silencioso é defeito —
/// toda varredura termina com um relatório, e a tela o mostra.
class ScanFolderFailure {
  final String path;
  final String error;

  const ScanFolderFailure(this.path, this.error);
}

class ScanReport {
  /// A permissão de mídia foi concedida? Sem ela, o scan nem
  /// roda — e o relatório diz isso, em vez de mostrar branco.
  final bool permissionGranted;

  /// Itens vindos do MediaStore (Android) ou da varredura de
  /// diretórios do sistema (desktop).
  final int mediaStoreCount;

  /// Itens vindos das pastas incluídas pela pessoa.
  final int folderCount;

  /// Pastas incluídas que não puderam ser lidas, com o motivo.
  final List<ScanFolderFailure> folderFailures;

  /// Arquivos que o MediaStore listou mas sumiram/ficaram
  /// ilegíveis antes do hash.
  final List<String> unreadablePaths;

  /// Erro nomeado da consulta ao MediaStore, quando houve.
  final String? mediaStoreError;

  /// Erro inesperado de um passo da varredura (#155): a rede
  /// de proteção do handler o captura e o relatório o nomeia
  /// — a galeria nunca fica muda. O texto já vem nomeado
  /// (`ERR_SCAN_...`) e o resumo o mostra como está.
  final String? erroInesperado;

  /// Relatório parcial (#162): a varredura ainda está andando
  /// e as contagens/falhas são as de até agora. O resumo muda
  /// de forma — "Varredura em andamento: N itens até agora" —
  /// nomeando desde já o que já falhou.
  final bool emAndamento;

  const ScanReport({
    required this.permissionGranted,
    this.mediaStoreCount = 0,
    this.folderCount = 0,
    this.folderFailures = const [],
    this.unreadablePaths = const [],
    this.mediaStoreError,
    this.erroInesperado,
    this.emAndamento = false,
  });

  int get totalItems => mediaStoreCount + folderCount;

  bool get hasProblems =>
      !permissionGranted ||
      mediaStoreError != null ||
      erroInesperado != null ||
      folderFailures.isNotEmpty ||
      unreadablePaths.isNotEmpty;

  /// A frase que a tela mostra. Nunca é um branco mudo: ou
  /// conta o que achou, ou nomeia o que falhou.
  String get resumo {
    if (erroInesperado != null) {
      return erroInesperado!;
    }
    if (!permissionGranted) {
      return 'ERR_SCAN_SEM_PERMISSAO: a permissão de fotos e vídeos '
          'não foi concedida — a varredura precisa dela. Conceda em '
          'Ajustes do Android → Apps → Cafofo → Permissões e toque '
          'em Escanear de novo.';
    }
    if (emAndamento) {
      // Parcial (#162): a contagem é a de até agora e as
      // falhas já ocorridas já são nomeadas — a faixa não
      // espera o passe fechar pra dizer o que quebrou.
      final buffer = StringBuffer()
        ..write('Varredura em andamento: $totalItems '
            '${totalItems == 1 ? 'item' : 'itens'} até agora.');
      if (mediaStoreError != null) {
        buffer.write(' ERR_SCAN_MEDIASTORE: $mediaStoreError.');
      }
      if (folderFailures.isNotEmpty) {
        buffer.write(' Pastas inacessíveis: '
            '${folderFailures.map((f) => f.error).join('; ')}.');
      }
      if (unreadablePaths.isNotEmpty) {
        buffer.write(' ${unreadablePaths.length} '
            '${unreadablePaths.length == 1 ? 'arquivo não pôde ser lido' : 'arquivos não puderam ser lidos'}.');
      }
      return buffer.toString();
    }
    final buffer = StringBuffer();
    if (mediaStoreError != null) {
      buffer.write('ERR_SCAN_MEDIASTORE: $mediaStoreError.');
    } else if (totalItems > 0) {
      buffer.write('Varredura: $totalItems '
          '${totalItems == 1 ? 'item encontrado' : 'itens encontrados'} '
          '($mediaStoreCount do aparelho, $folderCount de pastas '
          'incluídas).');
    } else {
      buffer.write('Varredura concluída: nenhuma foto ou vídeo no '
          'aparelho nem nas pastas incluídas.');
    }
    if (folderFailures.isNotEmpty) {
      buffer.write(
          ' Pastas inacessíveis: ${folderFailures.map((f) => f.error).join('; ')}.');
    }
    if (unreadablePaths.isNotEmpty) {
      buffer.write(' ${unreadablePaths.length} '
          '${unreadablePaths.length == 1 ? 'arquivo não pôde ser lido' : 'arquivos não puderam ser lidos'}.');
    }
    return buffer.toString();
  }
}
