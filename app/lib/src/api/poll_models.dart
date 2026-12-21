/// O voto de uma pessoa, com as posições das respostas que escolheu.
class PollVote {
  const PollVote({required this.userId, required this.choices});

  factory PollVote.fromJson(Map<String, dynamic> json) =>
      PollVote(userId: json['userId'] as String, choices: {for (final c in json['choices'] as List) c as int});

  final String userId;
  final Set<int> choices;
}

/// Uma votação rápida da família. A pergunta e as respostas não mudam depois de criadas.
class Poll {
  const Poll({
    required this.id,
    required this.createdByUserId,
    required this.question,
    required this.options,
    this.multipleChoice = false,
    this.closesAt,
    this.isOpen = true,
    this.votes = const [],
  });

  factory Poll.fromJson(Map<String, dynamic> json) => Poll(
    id: json['id'] as String,
    createdByUserId: json['createdByUserId'] as String,
    question: json['question'] as String,
    options: [for (final o in json['options'] as List) o as String],
    multipleChoice: json['multipleChoice'] as bool? ?? false,
    closesAt: switch (json['closesAt']) {
      final String at => DateTime.parse(at).toLocal(),
      _ => null,
    },
    isOpen: json['isOpen'] as bool? ?? true,
    votes: [for (final v in json['votes'] as List? ?? const []) PollVote.fromJson(v as Map<String, dynamic>)],
  );

  final String id;
  final String createdByUserId;
  final String question;
  final List<String> options;
  final bool multipleChoice;

  /// Quando fecha sozinha (null: só quando alguém a fechar).
  final DateTime? closesAt;
  final bool isOpen;
  final List<PollVote> votes;

  /// O que esta pessoa escolheu (vazio se ainda não votou).
  Set<int> choicesOf(String? userId) {
    for (final v in votes) {
      if (v.userId == userId) return v.choices;
    }
    return const {};
  }

  /// Quem escolheu esta resposta.
  List<String> votersOf(int option) => [
    for (final v in votes)
      if (v.choices.contains(option)) v.userId,
  ];

  /// As respostas com mais votos (várias num empate; nenhuma se ninguém votou).
  Set<int> get winners {
    final counts = [for (var i = 0; i < options.length; i++) votersOf(i).length];
    final best = counts.fold(0, (a, b) => a > b ? a : b);
    return best == 0
        ? const {}
        : {
            for (var i = 0; i < counts.length; i++)
              if (counts[i] == best) i,
          };
  }
}
