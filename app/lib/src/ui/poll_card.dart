import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../api/api_client.dart';
import '../api/models.dart';
import '../l10n/strings.dart';
import 'dates_pt.dart';
import 'design/components.dart';
import 'theme.dart';

/// Até quando se vota: "Até às 20:00", "Até amanhã às 20:00", "Até 24/12 às 20:00".
String describePollDeadline(DateTime closesAt, DateTime now) {
  final time = formatTime(closesAt);
  // Em UTC, para contar dias de calendário e não de 23 ou 25 horas.
  final days = DateTime.utc(
    closesAt.year,
    closesAt.month,
    closesAt.day,
  ).difference(DateTime.utc(now.year, now.month, now.day)).inDays;
  return switch (days) {
    0 => 'Até às $time'.tr,
    1 => 'Até amanhã às $time'.tr,
    _ => 'Até ${formatDayMonthShort(closesAt)} às $time'.tr,
  };
}

/// Uma votação: a pergunta, as respostas (um toque vota, outro tira o voto), quem votou em quê e quem falta. Serve no
/// Hoje e no ecrã das votações.
class PollView extends StatefulWidget {
  const PollView({
    super.key,
    required this.poll,
    required this.householdId,
    required this.details,
    required this.me,
    required this.onChanged,
    this.menu,
  });

  final Poll poll;
  final String householdId;
  final HouseholdDetails details;
  final String? me;

  /// Volta a ler, depois de votar.
  final Future<void> Function() onChanged;

  /// O menu de quem a pode fechar ou apagar.
  final Widget? menu;

  @override
  State<PollView> createState() => _PollViewState();
}

class _PollViewState extends State<PollView> {
  var _sending = false;

  Poll get _poll => widget.poll;

  Future<void> _vote(int option) async {
    final mine = _poll.choicesOf(widget.me);
    final choices = switch ((mine.contains(option), _poll.multipleChoice)) {
      (true, _) => {...mine}..remove(option),
      (false, true) => {...mine, option},
      (false, false) => {option},
    };
    setState(() => _sending = true);
    try {
      await context.read<ApiClient>().votePoll(widget.householdId, _poll.id, choices);
    } catch (e) {
      if (mounted) showError(context, e);
    }
    // Mesmo com uma falha: outra pessoa pode ter fechado a votação entretanto.
    await widget.onChanged();
    if (mounted) setState(() => _sending = false);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant);
    final author = widget.details.member(_poll.createdByUserId)?.displayName;
    final voted = {for (final v in _poll.votes) v.userId};
    final missing = [
      for (final m in widget.details.members)
        if (!voted.contains(m.userId)) m.displayName,
    ].join(', ');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(_poll.question, style: theme.textTheme.titleMedium),
                  Text(
                    [
                      ?author,
                      if (!_poll.isOpen)
                        'Fechada'.tr
                      else if (_poll.closesAt case final at?)
                        describePollDeadline(at, clock.now()),
                      if (_poll.isOpen && _poll.multipleChoice) 'Podes escolher várias'.tr,
                    ].join(' · '),
                    style: muted,
                  ),
                ],
              ),
            ),
            ?widget.menu,
          ],
        ),
        const SizedBox(height: KubicoSpace.s8),
        for (var i = 0; i < _poll.options.length; i++) _option(context, i),
        Padding(
          padding: const EdgeInsets.only(top: KubicoSpace.s4),
          child: Text(
            _poll.votes.isEmpty
                ? (_poll.isOpen ? 'Ainda ninguém votou.'.tr : 'Ninguém votou.'.tr)
                : missing.isEmpty
                ? 'Já todos votaram.'.tr
                : _poll.isOpen
                ? 'Falta votar: $missing'.tr
                : 'Não votou: $missing'.tr,
            style: muted,
          ),
        ),
      ],
    );
  }

  Widget _option(BuildContext context, int i) {
    final theme = Theme.of(context);
    final voters = [for (final id in _poll.votersOf(i)) ?widget.details.member(id)];
    final chosen = _poll.choicesOf(widget.me).contains(i);
    final won = !_poll.isOpen && _poll.winners.contains(i);
    final canVote = _poll.isOpen && !_sending;
    final names = voters.map((m) => m.displayName).join(', ');
    return Padding(
      padding: const EdgeInsets.only(bottom: KubicoSpace.s8),
      child: Semantics(
        button: _poll.isOpen,
        enabled: canVote,
        checked: chosen,
        inMutuallyExclusiveGroup: !_poll.multipleChoice,
        label: [
          _poll.options[i],
          if (won) 'mais votada'.tr,
          voters.isEmpty ? 'sem votos'.tr : 'votaram: $names'.tr,
        ].join(', '),
        onTap: canVote ? () => _vote(i) : null,
        excludeSemantics: true,
        child: Material(
          color: chosen ? theme.colorScheme.secondaryContainer : theme.colorScheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(KubicoRadius.field),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: canVote ? () => _vote(i) : null,
            child: Padding(
              padding: const EdgeInsets.all(KubicoSpace.s12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Icon(switch ((won, chosen, _poll.multipleChoice)) {
                        (true, _, _) => Icons.emoji_events_rounded,
                        (_, true, true) => Icons.check_box_rounded,
                        (_, false, true) => Icons.check_box_outline_blank_rounded,
                        (_, true, false) => Icons.radio_button_checked_rounded,
                        (_, false, false) => Icons.radio_button_unchecked_rounded,
                      }, color: won ? context.kubico.success : null),
                      const SizedBox(width: KubicoSpace.s8),
                      Expanded(
                        child: Text(
                          _poll.options[i],
                          style: theme.textTheme.bodyLarge?.copyWith(
                            fontWeight: won || chosen ? FontWeight.w700 : null,
                          ),
                        ),
                      ),
                      const SizedBox(width: KubicoSpace.s8),
                      Text('${voters.length}', style: theme.textTheme.titleMedium),
                    ],
                  ),
                  if (voters.isNotEmpty) ...[
                    const SizedBox(height: KubicoSpace.s8),
                    LinearProgressIndicator(
                      value: voters.length / widget.details.members.length,
                      minHeight: 6,
                      borderRadius: BorderRadius.circular(3),
                      color: context.kubico.area(KubicoArea.today).color,
                      backgroundColor: theme.colorScheme.surface,
                    ),
                    const SizedBox(height: KubicoSpace.s8),
                    Wrap(
                      spacing: KubicoSpace.s4,
                      runSpacing: KubicoSpace.s4,
                      children: [
                        for (final m in voters)
                          MemberAvatar(name: m.displayName, color: m.color, emoji: m.avatar, photo: m.photo, size: 24),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
