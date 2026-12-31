# Translations

Every text of QuickMD's interface, one table per language:

- [Polski](pl.csv)
- [简体中文](zh-Hans.csv)
- [Français](fr.csv)
- [Español](es.csv)

Each row has the English text, its translation and the place where it appears. GitHub shows the files as tables you can search.

## Correcting a text

- **A few corrections:** comment in [#69](https://github.com/b451c/quickmd/issues/69) with the English text and your wording.
- **Many corrections:** open the table on GitHub, press the pencil and change the translation column; GitHub turns your changes into a pull request. Or download the file, edit it in Numbers or another spreadsheet app and attach it in #69.
- **In Xcode:** edit `QuickMD/QuickMD/Localizable.xcstrings` and send a pull request.

Please leave the Key column as it is, and keep the placeholders (`%@`, `%lld`): the app puts a file name or a number there.

## A new language

Copy one of the tables, name it after your language (for example `ja.csv`) and replace the translations. A new language ships once it is complete.

The tables are made from QuickMD's String Catalogs, which the app is built from. Corrections are checked, put into the catalogs, and come with the next update.
