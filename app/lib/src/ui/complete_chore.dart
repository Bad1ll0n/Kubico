import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../api/api_client.dart';
import '../api/models.dart';
import '../l10n/strings.dart';
import '../offline/chore_queue.dart';
import '../session/session_controller.dart';
import 'chore_history_screen.dart';
import 'design/components.dart';
import 'theme.dart';

/// Quem gere conclui qualquer tarefa; quem usa, as suas e as de ninguém; quem só vê, nenhuma. Uma tarefa que se
/// repete só se faz uma vez em cada ocorrência: a seguinte fica à espera do seu dia.
bool canCompleteChore(Chore chore, {required ModuleAccess access, required String? me, required DateTime today}) =>
    chore.isAvailableOn(today) &&
    (access.canManage || (access.canParticipate && (chore.assigneeUserId == null || chore.assigneeUserId == me)));

/// Quem gere marca como feita a tarefa de outra pessoa (a criança sem telemóvel): pergunta quem a fez, com o
/// responsável escolhido. Os pontos vão para quem a fez.
Future<String?> _whoDidIt(BuildContext context, Chore chore, ModuleAccess access, HouseholdDetails? details) async {
  final me = context.read<SessionController>().user?.id;
  final assignee = chore.assigneeUserId;
  if (!access.canManage || assignee == null || assignee == me || details == null) return me;
  return showDialog<String>(
    context: context,
    builder: (context) => SimpleDialog(
      title: Text('Quem fez «${chore.title}»?'.tr),
      children: [
        for (final member in details.members)
          SimpleDialogOption(
            onPressed: () => Navigator.pop(context, member.userId),
            child: Row(
              children: [
                MemberAvatar(
                  name: member.displayName,
                  color: member.color,
                  emoji: member.avatar,
                  photo: member.photo,
                  size: 32,
                ),
                const SizedBox(width: 12),
                Expanded(child: Text(member.displayName)),
                if (member.userId == assignee) const Icon(Icons.check_rounded, size: 18),
              ],
            ),
          ),
      ],
    ),
  );
}

/// Conclui uma tarefa e diz o que aconteceu, com "Desfazer". Pede a foto, se a tarefa a pede; sem rede, fica na fila.
/// [onChanged] recebe a tarefa como ficou, ou null se é preciso voltar a ler (foi desfeita).
Future<void> completeChore(
  BuildContext context, {
  required HouseholdSummary household,
  required Chore chore,
  required HouseholdDetails? details,
  required void Function(Chore? updated) onChanged,
  Future<PickedPhoto?> Function(BuildContext context) pickPhoto = pickChorePhoto,
}) async {
  final api = context.read<ApiClient>();
  final queue = maybeChoreQueue(context, listen: false);
  final me = context.read<SessionController>().user?.id;
  final messenger = ScaffoldMessenger.of(context);
  try {
    final doneBy = await _whoDidIt(context, chore, household.accessTo(HouseholdModule.chores), details);
    if (doneBy == null || !context.mounted) return;
    final other = doneBy == me ? null : doneBy;
    String? photoId;
    if (chore.requiresPhoto) {
      final photo = await pickPhoto(context);
      if (photo == null || !context.mounted) return;
      photoId = await api.uploadChorePhoto(household.id, photo.bytes, photo.name);
    }
    final CompletedChore result;
    try {
      result = await api.completeChore(household.id, chore.id, photoId: photoId, doneByUserId: other);
    } on ApiException catch (e) {
      // Sem rede: fica na fila e envia-se quando a rede voltar (F4-14). Com foto não (a foto tem de ir antes).
      if (e.statusCode != 0 || queue == null || photoId != null) rethrow;
      await queue.enqueue(householdId: household.id, choreId: chore.id, title: chore.title, doneByUserId: other);
      if (!context.mounted) return;
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text('Sem ligação: fica feita aqui e envia-se quando houver rede.'.tr)));
      return;
    }
    if (!context.mounted) return;
    final (chore: updated, :points, :activityId) = result;
    onChanged(updated);
    celebratePoints(context, points);
    final next = updated.isDone ? null : details?.member(updated.assigneeUserId)?.displayName;
    final doer = other == null ? null : details?.member(other)?.displayName;
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(
            [
              if (doer != null && points > 0)
                (points == 1 ? '+1 ponto para $doer!'.tr : '+$points pontos para $doer!'.tr)
              else if (points > 0)
                (points == 1 ? '+1 ponto!'.tr : '+$points pontos!'.tr)
              else
                'Feito!'.tr,
              if (next != null && updated.rotates) 'Agora é a vez de $next.'.tr,
            ].join(' '),
          ),
          // Sai sozinho: ficando, um toque no botão que está por baixo desfazia sem querer.
          persist: false,
          duration: const Duration(seconds: 6),
          action: activityId == null
              ? null
              : SnackBarAction(
                  label: 'Desfazer'.tr,
                  onPressed: () async {
                    try {
                      await api.undoActivity(household.id, activityId);
                      onChanged(null);
                    } catch (e) {
                      messenger.showSnackBar(SnackBar(content: Text(errorText(e))));
                    }
                  },
                ),
        ),
      );
  } catch (e) {
    if (context.mounted) showError(context, e);
  }
}
