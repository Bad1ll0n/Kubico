import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../api/api_client.dart';
import '../api/models.dart';
import '../l10n/strings.dart';
import 'theme.dart';

/// A lista de compras para onde vão os artigos: com uma só, é essa; com várias, pergunta. Null se não houver ou se a
/// pessoa desistir.
Future<ShoppingList?> pickShoppingList(BuildContext context, String householdId) async {
  final List<ShoppingList> lists;
  try {
    lists = await context.read<ApiClient>().getLists(householdId);
  } catch (e) {
    if (context.mounted) showError(context, e);
    return null;
  }
  if (!context.mounted) return null;
  if (lists.isEmpty) {
    showError(context, 'Cria primeiro uma lista de compras.'.tr);
    return null;
  }
  if (lists.length == 1) return lists.single;
  return showDialog<ShoppingList>(
    context: context,
    builder: (context) => SimpleDialog(
      title: Text('Para que lista?'.tr),
      children: [
        for (final l in lists) SimpleDialogOption(onPressed: () => Navigator.pop(context, l), child: Text(l.name)),
      ],
    ),
  );
}
