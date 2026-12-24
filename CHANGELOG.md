# Novità

Le note di ogni versione, in italiano: la sezione di una versione diventa il testo del suo rilascio su
GitHub (vedi README › Release). Le versioni 0.1.0 e 0.2.0 sono descritte nei
[rilasci](https://github.com/massimilianolapuma/macspace/releases).

## [Unreleased]

### Novità

- **Accesso completo al disco.** Se scegli «Continua senza», MacSpace non te lo chiede più a ogni avvio. Se lo avevi dato e un aggiornamento lo ha tolto, te lo dice una volta sola. Lo trovi sempre in Impostazioni, e accanto al numero di cartelle non leggibili.

### Correzioni

- L'analisi salvata di una cartella su un disco esterno non va più persa se apri MacSpace con il disco scollegato: quando lo ricolleghi e scegli di nuovo la cartella, la ritrovi, se nel frattempo non ne hai analizzata un'altra.
- Se la cartella scelta sparisce mentre MacSpace è aperto, anche durante un'analisi, l'analisi salvata non viene più sostituita con una vuota o incompleta.

## [0.4.0] - 2026-12-05

MacSpace ora si aggiorna da solo.

### Novità

- **Aggiornamenti.** All'avvio MacSpace controlla se è uscita una nuova versione e te lo dice. Con «Aggiorna» la scarica, ne controlla la firma e la installa al riavvio: niente più zip da scaricare e sostituire a mano. Puoi rimandare, saltare una versione o spegnere il controllo in Impostazioni › Aggiornamenti; «Controlla aggiornamenti…» è anche nel menu MacSpace.
- Il controllo chiede a GitHub qual è l'ultima versione e non invia alcuna informazione sul tuo Mac. Un aggiornamento viene scaricato solo quando lo chiedi tu, e installato solo se porta la firma di MacSpace.
- Dopo un aggiornamento va dato di nuovo l'accesso completo al disco: per macOS ogni versione è un'app nuova.

Chi ha la 0.3.0 installa questa versione a mano un'ultima volta.

## [0.3.0] - 2026-12-04

MacSpace 0.3.0 parla anche inglese, mostra meglio su cosa stai agendo nei grafici e ti dice di più quando qualcosa non può essere fatto.

*MacSpace is now available in English too: it follows your system language, or the one you pick in Settings.*

### Novità

- **Italiano e inglese.** MacSpace segue la lingua del sistema; con qualsiasi altra lingua usa l'inglese. Numeri, dimensioni e date seguono la lingua scelta. Sui Mac con inglese britannico il Cestino si chiama «Bin», come nel Finder.
- **Impostazioni** (⌘,). Scegli la lingua dell'app: quella del sistema, italiano o inglese. Vale dal riavvio di MacSpace, che puoi fare dalla stessa finestra.
- **Menu dei grafici.** L'elemento su cui agisce il menu del clic destro resta illuminato finché il menu è aperto. Un clic destro su un'area vuota non apre più un menu vuoto.
- **Cartelle lette in parte.** Una cartella che MacSpace non ha potuto leggere per intero ha il lucchetto con la scritta «Letta in parte» e conta comunque i file che contiene direttamente; prima sembrava vuota. Su queste cartelle Cestino e copia locale non agiscono.
- **Interrompi anche durante un aggiornamento.** Puoi fermare l'aggiornamento dell'analisi salvata o scegliere un'altra cartella mentre è in corso.
- **Volumi esterni.** Se espelli o rinomini un volume mentre lo stai guardando, MacSpace se ne accorge e torna al disco di avvio o aggiorna il nome.

### Più chiaro quando serve

- **Foglio del Cestino.** Se il ricontrollo degli elementi dura più di un attimo, compare «Controllo degli elementi…».
- **Copia locale.** Se la rimozione non può partire (analisi in corso, un'altra operazione in corso), la conferma resta aperta e dice perché.
- **Anteprima.** Dopo uno spostamento nel Cestino, il pannello aperto passa al file successivo o si chiude: non mostra più file che sono nel Cestino.
- **Duplicati.** Le spunte seguono gli stessi controlli del Cestino; le copie accessibili ad altri utenti sono segnalate; il ruolo di ogni copia sta su una riga sua, con la spiegazione al passaggio del puntatore.
- **VoiceOver.** «Anteprima» apre gli stessi file del menu; i volumi e i loro dettagli si leggono riga per riga.

### Correzioni

- Un'analisi interrotta proprio negli ultimi istanti non viene più salvata come completa.
- «Aggiornamento in corso…» non resta più bloccato quando un aggiornamento viene sostituito da un altro.
- Se la cartella dell'ultima analisi non esiste più, all'avvio MacSpace torna al disco di avvio e ne scarta l'analisi salvata.
- Clic su «altri» due volte di seguito: l'evidenziazione delle righe dura ogni volta per intero. Dopo «Mostra meno» il grafico non resta illuminato.
- Subito dopo un ⌘-clic, il menu e ⌘Y contano già l'elemento appena selezionato.
- Con un solo elemento: «1 cartella non leggibile» nei dettagli del volume.
