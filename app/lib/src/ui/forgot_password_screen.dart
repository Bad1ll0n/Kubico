import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../api/api_client.dart';
import '../l10n/strings.dart';
import 'design/brand.dart';

/// "Esqueceste-te da palavra-passe?": pede um código por email e escolhe uma palavra-passe nova com ele. Em baixo, a
/// ajuda para os outros acessos (o PIN das crianças e a verificação em dois passos). Devolve o email quando a
/// palavra-passe mudou, para o ecrã de entrada o mostrar já escrito.
class ForgotPasswordScreen extends StatefulWidget {
  const ForgotPasswordScreen({this.email = '', super.key});

  final String email;

  @override
  State<ForgotPasswordScreen> createState() => _ForgotPasswordScreenState();
}

class _ForgotPasswordScreenState extends State<ForgotPasswordScreen> {
  final _formKey = GlobalKey<FormState>();
  late final _email = TextEditingController(text: widget.email);
  final _code = TextEditingController();
  final _password = TextEditingController();
  final _repeat = TextEditingController();
  var _codeSent = false;
  var _busy = false;
  String? _error;

  @override
  void dispose() {
    _email.dispose();
    _code.dispose();
    _password.dispose();
    _repeat.dispose();
    super.dispose();
  }

  Future<void> _sendCode() async {
    if (!_formKey.currentState!.validate()) return;
    await _run(() async {
      await context.read<ApiClient>().forgotPassword(_email.text.trim());
      if (mounted) setState(() => _codeSent = true);
    });
  }

  Future<void> _reset() async {
    if (!_formKey.currentState!.validate()) return;
    await _run(() async {
      await context.read<ApiClient>().resetPassword(_email.text.trim(), _code.text.trim(), _password.text);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Palavra-passe mudada. Já podes entrar.'.tr)));
      Navigator.of(context).pop(_email.text.trim());
    });
  }

  Future<void> _run(Future<void> Function() action) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final secondary = theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant);
    return Scaffold(
      appBar: AppBar(title: Text('Recuperar o acesso'.tr)),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 400),
              child: Form(
                key: _formKey,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Center(child: KubicoMark(size: 56)),
                    const SizedBox(height: 16),
                    Text('Esqueceste-te da palavra-passe?'.tr, style: theme.textTheme.titleLarge),
                    const SizedBox(height: 4),
                    Text(
                      _codeSent
                          ? 'Se houver uma conta com este email, enviámos-lhe um código de 8 algarismos. Vê também no spam.'
                                .tr
                          : 'Escreve o email da tua conta e enviamos-te um código para escolheres uma palavra-passe nova.'
                                .tr,
                      style: secondary,
                    ),
                    const SizedBox(height: 20),
                    TextFormField(
                      controller: _email,
                      enabled: !_codeSent,
                      decoration: const InputDecoration(labelText: 'Email'),
                      keyboardType: TextInputType.emailAddress,
                      autofillHints: const [AutofillHints.email],
                      validator: (v) => (v == null || !v.contains('@')) ? 'Indica um email válido.'.tr : null,
                      onFieldSubmitted: (_) => _codeSent ? null : _sendCode(),
                    ),
                    if (_codeSent) ...[
                      const SizedBox(height: 16),
                      TextFormField(
                        controller: _code,
                        decoration: InputDecoration(labelText: 'Código do email'.tr),
                        keyboardType: TextInputType.number,
                        autofillHints: const [AutofillHints.oneTimeCode],
                        validator: (v) => (v == null || v.trim().length != 8) ? 'O código tem 8 algarismos.'.tr : null,
                      ),
                      const SizedBox(height: 16),
                      TextFormField(
                        controller: _password,
                        decoration: InputDecoration(labelText: 'Palavra-passe nova'.tr),
                        obscureText: true,
                        autofillHints: const [AutofillHints.newPassword],
                        validator: (v) => (v == null || v.length < 8) ? 'Usa pelo menos 8 caracteres.'.tr : null,
                      ),
                      const SizedBox(height: 16),
                      TextFormField(
                        controller: _repeat,
                        decoration: InputDecoration(labelText: 'Repete a palavra-passe nova'.tr),
                        obscureText: true,
                        autofillHints: const [AutofillHints.newPassword],
                        validator: (v) => v != _password.text ? 'As palavras-passe não são iguais.'.tr : null,
                        onFieldSubmitted: (_) => _reset(),
                      ),
                    ],
                    if (_error != null) ...[
                      const SizedBox(height: 12),
                      Text(_error!, style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.error)),
                    ],
                    const SizedBox(height: 24),
                    FilledButton(
                      onPressed: _busy ? null : (_codeSent ? _reset : _sendCode),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        child: _busy
                            ? const SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2))
                            : Text(_codeSent ? 'Mudar a palavra-passe'.tr : 'Enviar código'.tr),
                      ),
                    ),
                    if (_codeSent)
                      TextButton(
                        onPressed: _busy ? null : _sendCode,
                        child: Text('Não chegou? Enviar outro código'.tr),
                      ),
                    const SizedBox(height: 32),
                    Text('Outros acessos'.tr, style: theme.textTheme.titleMedium),
                    const SizedBox(height: 8),
                    _Help(
                      icon: Icons.child_care_rounded,
                      title: 'Uma criança esqueceu-se do PIN'.tr,
                      text: 'Um adulto da casa muda-o: em «A casa», nos membros, toca no nome da criança e escolhe «Mudar PIN».'
                          .tr,
                    ),
                    _Help(
                      icon: Icons.phonelink_lock_rounded,
                      title: 'Não tens a app de autenticação'.tr,
                      text: 'Depois da palavra-passe, escolhe «Perdi o telemóvel: usar um código de recuperação» e escreve um dos códigos que guardaste ao ligar a verificação em dois passos.'
                          .tr,
                    ),
                    _Help(
                      icon: Icons.family_restroom_rounded,
                      title: 'Uma criança não sabe o código da família'.tr,
                      text: 'Um adulto vê-o em «A casa», nos membros, e pode mostrar o QR para a criança ler.'.tr,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Help extends StatelessWidget {
  const _Help({required this.icon, required this.title, required this.text});

  final IconData icon;
  final String title;
  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: theme.colorScheme.primary),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: theme.textTheme.titleSmall),
                const SizedBox(height: 2),
                Text(text, style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
