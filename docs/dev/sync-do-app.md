# Sincronização do app Android: fila de envio pra Timeline

Documento permanente do contrato de sincronização do app
(`mobile/`). Nasceu do bug #97: a fila de envio andava na tela e
**nada pousava no servidor**, sem erro visível em lugar nenhum.
Vale pro cliente Dart (`services/webdav_sync.dart`,
`services/media_scanner.dart`, `main.dart`).

## O caminho de upload

Destino de cada item: `/dav/Timeline/{ano}/{mês}/{arquivo}`, com
ano/mês tirados da data do item.

1. **Coleções antes do PUT.** WebDAV não cria diretórios-pai:
   PUT pra coleção inexistente responde `409 Conflict` (RFC 4918).
   O servidor só garante `Drive/` e `Timeline/` no espaço da
   usuária (`ensure_user_dirs`); ano e mês nascem do cliente.
   Antes do primeiro PUT pra uma pasta, o cliente garante a cadeia
   com `MKCOL` (`201` criou, `405` já existia — os dois valem).
   Sem isso, num espaço novo, **todo** upload falha com 409.
   Foi a causa-raiz 1 do #97, provada contra o servidor real:
   sem MKCOL, 409 e disco vazio; com MKCOL, 201 e arquivo listado.
2. **Pré-checagem por hash.** Antes de enviar bytes,
   `HEAD /api/files/check/{sha256}`. Se o conteúdo já existe no
   servidor, o cliente vincula o caminho via
   `POST /api/files/dedup` e marca o item sincronizado, sem
   reenviar o arquivo.
3. **Erro é nomeado e fica no item.** Nada de falha engolida:
   cada tentativa termina em sincronizado ou em falha com motivo
   registrado no item (ex.: `ERR_DAV_PUT_409`,
   `ERR_DAV_MKCOL_500`, `ERR_REDE: <detalhe>`,
   `ERR_ARQUIVO_SUMIU`). A interface mostra o motivo; contador
   solto sem causa é reprovação.
4. **Timeout em toda chamada.** Nenhuma requisição do caminho de
   sync roda sem prazo (padrão: 30 s). Requisição travada vira
   falha nomeada e a fila anda; "Enviando item N" eterno é o
   sintoma 5 do #97 e não pode voltar.

## A fila é persistente e retomável

- A fila (itens, status e erro de cada um) persiste em
  `sync_queue.json`, ao lado do `config.json`, salva a cada
  mudança de status.
- Reiniciar o app — inclusive depois de o Android matar o
  processo — retoma a fila persistida de onde ela estava.
- A varredura nova entra por **merge pelo hash**: item já
  conhecido mantém o status persistido (sincronizado não volta
  pra pendente por re-varredura); item novo entra como pendente.

## A varredura: de onde vem a mídia (#151)

Até o #151 o scan percorria uma lista fixa de caminhos com
`dart:io`, **sem recursão**: screenshots (subpasta) ficavam de
fora, WhatsApp/Telegram nem eram candidatos, e cada pasta
inacessível era engolida por um `catch` silencioso — a tela
mostrava o mesmo branco pra "sem mídia", "sem permissão" e
"pasta inacessível", e o sync de lista vazia reportava
"0 enviados, 0 erros". O contrato novo:

1. **MediaStore é a fonte do aparelho (Android).** O scan
   consulta o MediaStore (imagens + vídeos) pelo canal nativo
   `in.twolp.cafofo/mediastore`: caminho, nome, tamanho, data,
   MIME e caminho relativo de cada item. A origem
   (Câmera/WhatsApp/Screenshots/Telegram/Download) sai do
   caminho com o `detectSource` de sempre. Nada de lista fixa
   de caminhos pra mídia do sistema: quem cataloga o aparelho
   é o Android.
2. **Pastas incluídas pela pessoa.** A configuração guarda
   `extraScanFolders`: pastas que a pessoa adiciona nos
   Ajustes (e remove quando quer). O scan as percorre **com
   subpastas** via `dart:io`, pras extensões de mídia
   suportadas; a origem do item é a pasta, quando o
   `detectSource` não reconhece o caminho.
3. **Fora do Android** (desktop/testes), vale a varredura de
   diretórios como antes.
4. **Permissão é respeitada e nomeada.** O resultado do
   pedido de permissão manda no scan: negada, o scan não roda
   mudo — a tela diz `ERR_SCAN_SEM_PERMISSAO` em linguagem
   clara, com o caminho pra conceder. Permissão parcial
   (Android 14+: "só selecionadas") vale pelo que o
   MediaStore enxergar, e o relatório diz que a permissão é
   parcial quando o sistema informar.
5. **Relatório do scan, sempre.** Cada varredura produz um
   relatório: quantos itens, quantos por fonte, quais pastas
   incluídas falharam (caminho + motivo nomeado, ex.:
   `ERR_SCAN_PASTA_INACESSIVEL: <path> (<motivo>)`) e o
   estado da permissão. A galeria mostra o relatório; o
   estado vazio só aparece com a causa escrita — "vazio de
   verdade" continua sendo o único branco permitido.
6. **Hash e fila não mudam.** O MediaStore devolve
   metadados; o hash continua calculado do arquivo, por
   stream, em isolate — o id do item segue sendo o sha256 e
   o merge da fila segue por hash.
7. **Nenhum passo mata a varredura em silêncio (#155).** O
   handler inteiro tem rede de proteção: exceção inesperada
   em qualquer passo vira relatório nomeado na tela
   (`ERR_SCAN_INESPERADO: <erro>`), com os itens dos passos
   que tiveram sucesso preservados — nunca galeria muda com
   o texto genérico de vazio. Vale também pro canal de
   permissão: exceção do canal nativo é erro nomeado, nunca
   "permissão concedida" por omissão.
8. **O despacho do hash do MediaStore também é por função
   de topo (#159).** O passo 1 não monta `Isolate.run`
   dentro do handler: quem despacha é
   `hashMediaStoreInIsolate(entries)`, função de topo que
   copia a lista de entradas pra local e cruza o isolate
   com a closure capturando só a cópia — o mesmo molde de
   `scanFoldersInIsolate` do passo das pastas (#155). A
   closure nascida dentro do método da tela captura o grafo
   do `State` até o `WidgetsFlutterBinding` e o Dart recusa
   a mensagem ("object is unsendable"), matando o passo com
   `ERR_SCAN_MEDIASTORE` — defeito reproduzido na bancada
   contra a dev.297. Falha real de consulta ou de hash
   continua nomeada `ERR_SCAN_MEDIASTORE` no relatório; o
   que este item proíbe é a morte por travessia.
9. **A varredura entrega em lotes, sem esperar o passe
   inteiro (#162).** Até o #159 o handler aguardava consulta
   + hash de tudo + pastas pra só então montar a galeria:
   numa biblioteca real, a tela ficava vazia atrás do
   "Escaneando..." por todo o passe. O contrato novo: quem
   orquestra é o `ScanRunner` (`services/scan_runner.dart`),
   que emite **lotes** (`ScanBatch`) à medida que cada etapa
   produz — o hash do MediaStore anda em **pedaços** (cada
   pedaço cruza o isolate pela função de topo do item 8 e o
   lote dele entra na galeria assim que volta), e as pastas
   incluídas emitem **um lote por pasta**, pelo despacho de
   topo do #155. Cada lote parcial:
   - entra na galeria por **merge parcial**
     (`SyncQueueStore.mergeBatch`): item novo entra, item
     conhecido mantém status/favorito/erro — e item que a
     varredura ainda não alcançou **não some** da lista no
     meio do passe;
   - atualiza o relatório como **parcial**
     (`ScanReport.emAndamento`): a faixa diz "Varredura em
     andamento: N itens até agora", com as falhas já
     nomeadas até ali;
   - persiste a fila, pra um processo morto no meio do
     passe não perder o que já chegou.
   O **merge final** (`mergeScanned`, semântica de sempre:
   quem não foi reencontrado sai da lista) só roda quando o
   runner emite o lote final (`done`), que também fecha o
   relatório — a contagem e as falhas do relatório final
   são as do passe inteiro, como no #151.
   **Cancelar/recomeçar não deixa zumbi:** cada chamada do
   handler carrega um número de geração; lote de geração
   superada não se aplica (não mescla, não persiste, não
   mexe no relatório nem no indicador) — tocar em escanear
   de novo, ou a tela morrer no meio, encerra a varredura
   velha sem corromper a fila. Se um passo lança no meio do
   passe, vale o item 7: os lotes já aplicados ficam, o
   merge final **não** roda, e o relatório fecha com
   `ERR_SCAN_INESPERADO` e as contagens até ali.
   **A guarda dos #155/#159 vale inteira:** o runner mora
   em serviço, não na tela; toda travessia de isolate do
   caminho incremental continua sendo função de topo com
   cópia local (`hashMediaStoreInIsolate`,
   `scanFoldersInIsolate`, `scanDesktopDirsInIsolate`) —
   nenhuma closure nascida no handler cruza isolate.

## Varredura fora da thread principal

- Varredura de diretórios e cálculo de hash rodam em isolate
  separado. A thread de UI não faz trabalho pesado de varredura
  nem de sync (sintoma do ANR do #97).
- **Closures de `Isolate.run` capturam só valores enviáveis**
  (variáveis locais, parâmetros, funções estáticas/de topo).
  Referenciar campo da tela na closure captura o objeto da
  tela, que não atravessa isolates: o `Isolate.run` lança na
  largada (#155). Quem chama prepara os dados em locais
  antes de despachar. E a regra vale pra **toda** travessia
  do scan, não só pras pastas: cada passo que cruza isolate
  tem a sua função de despacho de topo (`scanFoldersInIsolate`,
  `hashMediaStoreInIsolate`), que copia os dados pra local
  antes de despachar — nenhuma closure de `Isolate.run`
  nasce dentro do método da tela (#159).
- O hash é calculado por **stream** (`sha256` sobre
  `File.openRead()`), sem carregar o arquivo inteiro em memória:
  vídeo de gigabytes não pode custar gigabytes de RAM nem
  segundos de UI travada.
- A entrega incremental (#162) não muda isto: o `ScanRunner`
  roda no isolate da tela só **orquestrando** — aguarda cada
  pedaço voltar do isolate de trabalho e emite o lote; o
  trabalho pesado (hash, percorrer pastas) segue inteiro nos
  isolates despachados pelas funções de topo.

## Estados reais na tela

A galeria distingue, sem exceção:

- **varrendo**: indicador e texto de varredura em andamento;
  do primeiro lote em diante (#162), a galeria já mostra os
  itens que chegaram e a faixa de relatório parcial com a
  contagem até agora — filtros e rolagem funcionam sobre o
  que já está na lista;
- **fila viva**: pendentes/enviando com progresso, e falhas com
  o motivo visível por item;
- **vazio de verdade**: só depois de a varredura terminar sem
  achar nada.

Mostrar "nenhuma mídia" durante a varredura é vazio falso —
foi o sintoma 1 do #97 ("lista em branco") e é defeito.

## Prova deste contrato

Teste unitário sozinho **não** prova este contrato (critério
fixado pela Lumen em 2026-12-21, lição do #62). A prova é o
harness ponta-a-ponta `scripts/e2e-sync-local.sh`:

1. sobe o servidor Cafofo real, local, com espaço vazio;
2. roda o teste de integração do app
   (`mobile/test/sync_e2e_test.dart`) com scanner, fila e sync
   reais falando HTTP com esse servidor;
3. confere os itens **no servidor**: listagem de
   `/api/files` e check por hash de cada arquivo enviado.

Só com os itens pousados e conferidos no servidor o conserto
está provado. O aceite em aparelho real (instalar o build novo
no tablet e sincronizar de verdade) continua sendo etapa da
usuária, declarada no laudo do ticket.
