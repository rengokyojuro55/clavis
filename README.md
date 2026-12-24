# Clavis

App di posta per iPhone (iOS 18 o più recente), con grafica Liquid Glass da iOS 26. Funziona con Gmail, Libero, Virgilio, iCloud, Yahoo, Tiscali, Aruba e altri servizi IMAP.

## Scaricare l'app

1. Apri le **Release** e scegli l'ultima.
2. In **Assets** scarica `Clavis.ipa`.
3. Firmalo e installalo sopra la versione attuale, con lo stesso certificato.

## Com'è fatta

- `Lettera/`: il codice Swift. Il nome interno è rimasto quello del primo progetto, così gli aggiornamenti si installano sopra l'app esistente.
- `project.yml`: la descrizione del progetto per XcodeGen.
- `.github/workflows/build-ipa.yml`: la build che crea l'IPA non firmato.

## Privacy e assistenza

- [Informativa sulla privacy](PRIVACY.md)
- Per un problema apri una segnalazione nelle [Issues](https://github.com/rengokyojuro55/clavis/issues), senza scrivere password, chiavi o il contenuto delle tue email: la pagina è pubblica.

Password e chiavi non stanno in questo repository: restano nel Portachiavi dell'iPhone.
