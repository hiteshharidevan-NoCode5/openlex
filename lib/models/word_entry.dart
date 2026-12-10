class SenseItem {
  final String partOfSpeech;
  final String definition;
  final String? simpleDefinition;
  final String? example;

  SenseItem({
    required this.partOfSpeech,
    required this.definition,
    this.simpleDefinition,
    this.example,
  });
}

class WordEntry {
  final int id;
  final String word;
  final String? ipa;
  final List<SenseItem> senses;
  final List<String> synonyms;
  final List<String> antonyms;

  WordEntry({
    required this.id,
    required this.word,
    this.ipa,
    required this.senses,
    this.synonyms = const [],
    this.antonyms = const [],
  });
}
