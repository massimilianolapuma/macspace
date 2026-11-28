# Audit di MacSpace

**Revisione del 26 novembre 2026** · branch `feat/7-intelligence-trash` · commit `90be378aa6665c8e2aeaadc325a3d2cbff0a2acd`

MacSpace è un’app SwiftUI/AppKit per macOS 27 con un package Swift indipendente dalla UI. Nel checkout sono presenti la scansione di disco o cartella, treemap, raggiera, suggerimenti, selezione, conferma, Cestino di sistema e cronologia di sessione. La priorità è fare in modo che l’azione sul disco corrisponda all’oggetto e al contenuto che l’utente ha confermato.

## Sicurezza

### SEC-01 · P1 · Il Cestino non verifica l’identità dell’oggetto confermato

**Evidenza.** Il reader espone già device e inode. Lo store usa l’inode per deduplicare gli hard link, ma non lo conserva come identità del nodo. Il controllo finale confronta tipo, stato di mount e appartenenza a un insieme di device ammessi. Sugli antenati fino alla radice controlla soltanto il tipo. L’operazione finale riceve il percorso. Un oggetto diverso con stesso percorso, tipo e volume può quindi soddisfare i controlli anche se il cambiamento è già avvenuto prima della verifica. È distinto dalla finestra residua tra verifica e operazione, già annotata come S3. [Metadati](../MacSpaceCore/Sources/MacSpaceCore/Scan/DirectoryEntry.swift#L8) · [Inserimento](../MacSpaceCore/Sources/MacSpaceCore/Scan/ScanStore.swift#L100) · [Verifica e spostamento](../MacSpaceCore/Sources/MacSpaceCore/Scan/ScanStore%2BTrash.swift#L120)

**Intervento.** Legare il consenso a generazione della scansione, percorso e identità osservata dell’oggetto. Conservare in forma compatta `(device, fileID)` o un’identità equivalente affidabile per foglia e antenati rilevanti. Verificare la catena dalla radice effettiva con accesso per componenti e rifiutare identità assenti, incongruenti o riletture fallite. Applicare la stessa verifica quando lo scanner apre una directory già accodata. Il controllo sul componente finale di `open` da solo non copre gli antenati. Misurare il costo per nodo prima di scegliere la rappresentazione. Il percorso è l’input dell’API pubblica di Cestino, quindi documentare la finestra residua anche dopo aver ridotto l’intervallo. [Apple, open(2)](https://developer.apple.com/library/archive/documentation/System/Conceptual/ManPages_iPhoneOS/man2/open.2.html) · [Apple, FileManager.trashItem](https://developer.apple.com/documentation/foundation/filemanager/trashitem(at:resultingitemurl:))

**Accettazione.** Con metadati iniettati e `RecordingDiskActions`, un’identità diversa a parità di tipo e device, una catena di antenati cambiata e un’identità non verificabile producono zero chiamate al backend. Il caso stabile continua a muovere e aggiornare l’albero. Misurare memoria e latenza con una fixture sintetica ampia.

### SEC-02 · P1 · La verifica delle cartelle si basa su una lista storica e può considerare completa una lettura parziale

**Evidenza.** Il controllo prima del Cestino visita i discendenti dello snapshot e giudica le sole directory. Le nuove voci sfuggono al controllo del sottoalbero, come già annotato in S4. Separatamente, il reader scarta record con errore per-entry o malformati senza restituire lo stato di incompletezza, e lo store non marca come non verificate le directory dataless che decide di non visitare. Un contenitore può quindi essere trattato come verificato anche quando una parte del suo contenuto è sconosciuta. [Verifica del sottoalbero](../MacSpaceCore/Sources/MacSpaceCore/Scan/ScanStore%2BTrash.swift#L196) · [Reader](../MacSpaceCore/Sources/MacSpaceCore/Scan/DirectoryReader.swift#L27) · [Discesa dello scanner](../MacSpaceCore/Sources/MacSpaceCore/Scan/ScanStore.swift#L125)

**Intervento.** Propagare una lettura tipizzata con voci, completezza e motivo. Distinguere annullamento, directory non visitata, errore di singola voce e fine riuscita. Prima di spostare una directory verificare il sottoalbero corrente con metadati, senza seguire symlink, attraversare mount o idratare contenuti cloud. Applicare le regole pertinenti anche ai discendenti che sono file. Se il contenuto cambia in modo rilevante per il consenso, richiedere una nuova conferma. Quando la verifica resta incompleta, usare un esito bloccante con un motivo comprensibile. Tenere la verifica cancellabile prima della fase di spostamento.

**Accettazione.** Una fixture di metadati con un discendente protetto comparso dopo la scansione, un errore per-entry, una directory non visitata o uno stato cloud non verificabile produce zero chiamate al backend per l’intera cartella. Una cartella interamente verificata con contenuto ordinario mantiene il comportamento attuale.

### SEC-03 · P2 · Il controllo dei file aperti comunica più certezza di quanta ne abbia

**Evidenza.** `isComplete` indica che è stato possibile elencare i PID. I fallimenti o le troncature delle liste di descrittori e le letture fallite dei vnode non confluiscono nello stato finale. L’implementazione documenta anche l’esclusione di mapping e working directory. Il match avviene per percorso, quindi due hard link allo stesso oggetto possono risultare distinti. La lista è riutilizzata per tutto il lotto. [OpenFileSet](../MacSpaceCore/Sources/MacSpaceCore/Actions/OpenFiles.swift#L4) · [Descrittori](../MacSpaceCore/Sources/MacSpaceCore/Actions/OpenFiles.swift#L103) · [Uso nel lotto](../MacSpaceCore/Sources/MacSpaceCore/Scan/ScanStore%2BTrash.swift#L107)

**Intervento.** Separare successo dell’elenco dei processi, copertura effettiva dei descrittori e corrispondenze osservate. Distinguere i processi terminati durante la lettura dalle ispezioni non riuscite quando il sistema lo consente. Confrontare identità del filesystem quando disponibile e misurare l’invecchiamento dello snapshot nei lotti lunghi. Definire quali stati parziali bloccano le azioni a rischio più alto e presentare la verifica come parziale quando lo è.

**Accettazione.** Verificare con dati iniettati i casi di descrittore illeggibile, processo terminato, lista troncata e stesso oggetto rappresentato da due percorsi. Nessuno stato parziale viene presentato come garanzia di assenza di file aperti.

### SEC-04 · P2 · Le valutazioni euristiche possono autorizzare pre-selezioni troppo ampie

**Evidenza.** Un identificatore non associato a un’app indicizzata può diventare `.safe` in base all’età. Un’immagine disco in Download può ricevere lo stesso livello dal nome e dalla posizione. Tutti i suggerimenti `.safe` partono spuntati e la UI li chiama «Sicuro da eliminare». Al commit il core confronta il livello, mentre il foglio mostra anche motivo e proprietario. È possibile che cambi il motivo mantenendo lo stesso livello, in particolare con informazioni sull’app o sul provider aggiornate all’ultimo momento. [Regole](../MacSpaceCore/Sources/MacSpaceCore/Safety/SafetyRules.swift#L129) · [Preselezione](../MacSpaceCore/Sources/MacSpaceCore/Safety/Suggestions.swift#L18) · [Etichetta](../App/MacSpace/SafetyText.swift#L4) · [Conferma](../App/MacSpace/Views/Trash/TrashConfirmationSheet.swift#L390)

**Intervento.** Riservare la preselezione a categorie esplicite con evidenza di rigenerabilità. Presentare residui basati su assenza nell’indice e immagini disco ambigue come da verificare. Collegare il consenso a livello, motivo e proprietà rilevanti dell’elemento, oltre all’identità di SEC-01. Rendere riconoscibile l’effetto sui dati sincronizzati nella conferma e conservare lo stato sconosciuto quando le sonde cloud non danno un esito affidabile. [Sonde iCloud](../MacSpaceCore/Sources/MacSpaceCore/Safety/SafetyTypes.swift#L118)

**Accettazione.** Un’app assente dall’indice e un’immagine disco generica non ricevono la spunta automatica. Un nuovo motivo cloud a parità di livello richiede un nuovo consenso e il backend resta fermo fino alla conferma.

### SEC-05 · P3 · L’accesso completo al disco è presentato prima della scelta del perimetro

**Evidenza.** L’onboarding appare all’apertura in base a `isReadableFile` sul database TCC di sistema. La UI permette di continuare senza accesso completo. Il progetto abilita Hardened Runtime e usa un file entitlements vuoto. Nel codice tracciato non ho rilevato richieste di rete o invio di percorsi. Il controllo di leggibilità è un indizio locale e la copertura effettiva dipende anche dalle singole directory. [Sonda](../App/MacSpace/FullDiskAccess.swift#L3) · [Onboarding](../App/MacSpace/Views/ContentView.swift#L266) · [Build](../project.yml#L19) · [Entitlements](../App/MacSpace/MacSpace.entitlements)

**Intervento.** Contestualizzare la richiesta quando l’utente sceglie il disco o incontra accessi negati. Usare i risultati della scansione per descrivere la copertura. Per la revisione di distribuzione, verificare le proprietà dell’app firmata e il comportamento prima e dopo la concessione di accesso.

**Accettazione.** Il flusso cartella funziona senza concessione preventiva. Il flusso disco distingue scansione completa, parziale e interrotta in base alle evidenze disponibili.

## Qualità del codice e del prodotto

### CODE-01 · P2 · Rendere espliciti copertura della scansione e spazio recuperabile

Lo stato di completamento mostra il conteggio dei file senza usare `summary.unreadable`. Tra i suggerimenti, lo stato vuoto può dire «qui è tutto in ordine» anche su una scansione con directory illeggibili. La conferma e il risultato usano «spazio liberato» per byte stimati dopo lo svuotamento, e `PrivateSize` restituisce un numero anche quando salta porzioni o manca la stima. Esporre uno stato tipizzato con stima disponibile, parziale o sconosciuta, sfruttando i dati di SEC-02. Distinguere byte esaminati, byte spostati e stima dopo svuotamento. Verificare una scansione parziale, una stima assente e un volume con blocchi condivisi. [Stato scansione](../App/MacSpace/Views/ContentView.swift#L163) · [Stato suggerimenti](../App/MacSpace/Views/Sidebar/SuggestionsView.swift#L40) · [Stima](../MacSpaceCore/Sources/MacSpaceCore/Actions/PrivateSize.swift#L13) · [Risultato](../App/MacSpace/Views/Trash/TrashResultView.swift#L82)

### CODE-02 · P2 · Mantenere coerente il conteggio degli hard link dopo il Cestino

Durante la scansione i byte sono attribuiti al primo link incontrato e gli altri valgono zero. Se il primo viene spostato, l’albero sottrae tutti i byte anche se un altro link rimane visibile. Conservare la relazione tra i nodi del gruppo e riassegnare il conteggio a un link superstite o invalidare e ricalcolare il totale pertinente. La scelta deve mantenere coerenti grafici, categorie ed età. Verificare con due link in directory distinte e spostamento simulato del link a cui sono attribuiti i byte. [Deduplica](../MacSpaceCore/Sources/MacSpaceCore/Scan/ScanStore.swift#L104) · [Aggiornamento dell’albero](../MacSpaceCore/Sources/MacSpaceCore/Model/FileTree.swift#L117)

### CODE-03 · P3 · Ridurre il lavoro duplicato nelle query di UI

`isInsideSelection` ricostruisce la mappa dei genitori a ogni interrogazione, anche per righe e nodi accessibili dei grafici. Derivare la mappa una volta per snapshot e riusarla. Per il foglio Cestino, raggruppare risoluzione, righe, percorsi e verdetti in una query dell’attore `ScanStore` legata alla generazione della scansione. Oggi il modello usa più chiamate asincrone per riga. Conservare la rivalutazione finale di SEC-01 e SEC-04. Profilare la selezione sul grafico più popolato e l’apertura di un lotto ampio, registrando latenza e numero di chiamate all’attore. [Mappa per elemento](../App/MacSpace/ScanModel%2BSelection.swift#L30) · [Query del foglio](../App/MacSpace/ScanModel%2BTrash.swift#L57)

### CAP-01 · Da allineare · Ricerca

Nel commit esaminato non ho trovato un campo di ricerca, un comando corrispondente o un’API di ricerca del core esposta alla UI. Il lookup interno per percorso esatto serve a navigazione e suggerimenti. Verificare quale revisione contiene la funzione descritta prima di aprire un lavoro d’implementazione. Se la ricerca deve essere aggiunta a questo branch, legare i risultati alla generazione della scansione ed escludere nodi rimossi. L’eventuale azione dai risultati deve passare per la stessa selezione e conferma del Cestino. [Toolbar](../App/MacSpace/Views/ContentView.swift#L95) · [Lookup interno](../MacSpaceCore/Sources/MacSpaceCore/Model/FileTree.swift#L305)

## Verifiche e consegna all’agente

- **Core.** `swift test --package-path MacSpaceCore` completato con 281 test passati e 3 benchmark opt-in saltati. Eseguito con scratch e cache del compilatore in una directory temporanea.
- **App.** Build Debug arm64 riuscita con Xcode 27.2 e Swift 6.4.2 usando `CODE_SIGNING_ALLOWED=NO`. L’accesso alle cache Xcode è stato necessario per la risoluzione del package.
- **Ambito.** Analisi statica del checkout, build e suite esistente. Restano da verificare con una build firmata i flussi GUI, VoiceOver, TCC, iCloud, ripristino dal Finder e comportamento su volumi esterni o di rete. Durante l’audit non è stata eseguita un’azione sul Cestino reale. I finding descrivono difetti dedotti dal codice e i criteri di accettazione sono verifiche per gli interventi futuri.
- **Ordine.** Affrontare SEC-01 e SEC-02 insieme. Proseguire con i controlli del consenso e dei file aperti, poi con contabilità e copertura. Per i test del core usare fixture temporanee e backend registrante. Conservare la conferma esplicita, l’azione di sistema e l’aggiornamento in memoria dopo esito positivo. Eseguire la suite e la build dopo ogni intervento sul flusso del Cestino.
