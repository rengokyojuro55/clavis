# Clavis

App di posta per iPhone (iOS 18 o più recente), con grafica Liquid Glass da iOS 26. Funziona con Gmail, Libero, Virgilio, iCloud, Yahoo, Tiscali, Aruba e altri servizi IMAP.

## Scaricare l'app

1. Apri la scheda **Actions** e scegli l'ultima build con la spunta verde.
2. In fondo, in **Artifacts**, scarica **Clavis-IPA**: dentro lo zip c'è `Clavis.ipa`.
3. Firmalo e installalo sopra la versione attuale, con lo stesso certificato.

## Com'è fatta

- `Lettera/`: il codice Swift. Il nome interno è rimasto quello del primo progetto, così gli aggiornamenti si installano sopra l'app esistente.
- `project.yml`: la descrizione del progetto per XcodeGen.
- `.github/workflows/build-ipa.yml`: la build che crea l'IPA non firmato.

Password e chiavi non stanno in questo repository: restano nel Portachiavi dell'iPhone.
