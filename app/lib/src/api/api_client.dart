import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../l10n/strings.dart';
import '../offline/response_cache.dart';
import 'models.dart';

/// Um ficheiro a enviar num pedido multipart.
/// Um ficheiro a enviar (ou nenhum, só os campos) num pedido multipart, com os campos de texto que o acompanham.
typedef _Upload = ({String field, List<int>? bytes, String filename, Map<String, String> fields});

/// A palavra-passe está certa mas a conta tem verificação em dois passos: falta o código, que se envia com
/// [challengeToken] (vale 5 minutos) em [ApiClient.loginWithCode].
class TwoFactorRequired implements Exception {
  const TwoFactorRequired(this.challengeToken);

  final String challengeToken;

  @override
  String toString() => 'Falta o código da verificação em dois passos.'.tr;
}

/// Erro devolvido pela API, já com uma mensagem pronta a mostrar ao utilizador. [code] é o código que alguns erros
/// trazem para a app decidir o que fazer (por exemplo, "points-spent": pede-se confirmação e repete-se com force).
class ApiException implements Exception {
  const ApiException(this.statusCode, this.message, {this.code});

  final int statusCode;
  final String message;
  final String? code;

  bool get isUnauthorized => statusCode == 401;

  /// Desfazer ou não aceitar uma tarefa cujos pontos já foram trocados (pode-se confirmar com force).
  bool get isPointsSpent => code == 'points-spent';

  @override
  String toString() => message;
}

class ApiClient {
  ApiClient({required this.baseUrl, http.Client? httpClient, this.deviceKind}) : _http = httpClient ?? http.Client();

  final String baseUrl;
  final http.Client _http;

  /// Em que tipo de dispositivo corre a app (android, ios, windows, macos, linux, web), para a lista de sessões.
  final String? deviceKind;

  /// Token JWT da sessão atual; null quando ninguém tem sessão iniciada.
  String? accessToken;

  /// Chamado quando um pedido com sessão recebe 401 (o token de acesso expirou): renova a sessão e, se conseguir,
  /// o pedido repete-se uma vez. Quem o define é o SessionController.
  Future<bool> Function()? onUnauthorized;

  /// Quanto se espera por uma resposta. Numa rede fraca (portal cativo, Wi-Fi do supermercado que "liga" mas não
  /// passa nada) o pedido ficava pendurado minutos; assim passa a "sem ligação" e entra o modo sem rede.
  Duration timeout = const Duration(seconds: 20);

  /// O servidor espera até 90 s pelo Claude; aqui um pouco mais, para chegar a resposta dele.
  Duration assistantTimeout = const Duration(seconds: 100);

  /// O mesmo para os envios de ficheiros (fotos), mais lentos.
  Duration uploadTimeout = const Duration(seconds: 60);

  /// A última resposta de cada leitura, para abrir sem rede (F4-14). Null nos testes que não a usam.
  ResponseCache? cache;

  /// Verdadeiro quando o que está no ecrã veio da cópia guardada (sem ligação); volta a falso no primeiro pedido que
  /// chega ao servidor. A app mostra um aviso enquanto for verdadeiro.
  final showingCopy = ValueNotifier<bool>(false);

  /// Pedidos de autenticação: um 401 aqui não se resolve renovando a sessão.
  static const _authPaths = {
    '/api/auth/login/2fa',
    '/api/auth/login',
    '/api/auth/register',
    '/api/auth/refresh',
    '/api/auth/logout',
    '/api/auth/child/profiles',
    '/api/auth/child/login',
  };

  // --- Autenticação ---

  Future<AuthResult> register(String email, String password, String displayName) async => AuthResult.fromJson(
    await _send('POST', '/api/auth/register', body: {'email': email, 'password': password, 'displayName': displayName}),
  );

  /// Pede um código por email para mudar a palavra-passe. A resposta é a mesma haja ou não conta com este email.
  Future<void> forgotPassword(String email) => _send('POST', '/api/auth/password/forgot', body: {'email': email});

  /// Troca o código do email por uma palavra-passe nova (termina as sessões abertas em todos os aparelhos).
  Future<void> resetPassword(String email, String code, String newPassword) =>
      _send('POST', '/api/auth/password/reset', body: {'email': email, 'code': code, 'newPassword': newPassword});

  /// Entra com email e palavra-passe. Com verificação em dois passos, lança [TwoFactorRequired].
  Future<AuthResult> login(String email, String password) async {
    final json =
        await _send('POST', '/api/auth/login', body: {'email': email, 'password': password}) as Map<String, dynamic>;
    if (json['twoFactorRequired'] == true) throw TwoFactorRequired(json['challengeToken'] as String);
    return AuthResult.fromJson(json);
  }

  /// O segundo passo da entrada: o código da app de autenticação (ou um de recuperação).
  Future<AuthResult> loginWithCode(String challengeToken, String code) async => AuthResult.fromJson(
    await _send('POST', '/api/auth/login/2fa', body: {'challengeToken': challengeToken, 'code': code}),
  );

  Future<({bool enabled, int recoveryCodesLeft})> getTwoFactor() async {
    final json = await _send('GET', '/api/account/2fa') as Map<String, dynamic>;
    return (enabled: json['enabled'] as bool, recoveryCodesLeft: json['recoveryCodesLeft'] as int);
  }

  /// Começa a ligar (pede a palavra-passe): o segredo (para escrever à mão) e o endereço para o código QR.
  Future<(String, String)> setUpTwoFactor(String password) async {
    final json = await _send('POST', '/api/account/2fa/setup', body: {'password': password}) as Map<String, dynamic>;
    return (json['secret'] as String, json['uri'] as String);
  }

  /// Confirma com um código da app; devolve os códigos de recuperação (só se mostram desta vez).
  Future<List<String>> enableTwoFactor(String code) async {
    final json = await _send('POST', '/api/account/2fa/enable', body: {'code': code}) as Map<String, dynamic>;
    return (json['recoveryCodes'] as List).cast<String>();
  }

  Future<void> disableTwoFactor(String password, String code) =>
      _send('POST', '/api/account/2fa/disable', body: {'password': password, 'code': code});

  /// Troca o refresh token por um par novo (o antigo deixa de servir).
  Future<AuthResult> refreshSession(String refreshToken) async =>
      AuthResult.fromJson(await _send('POST', '/api/auth/refresh', body: {'refreshToken': refreshToken}));

  /// Termina a sessão deste dispositivo.
  Future<void> logout(String refreshToken) => _send('POST', '/api/auth/logout', body: {'refreshToken': refreshToken});

  /// Termina a sessão em todos os dispositivos. Os endereços de calendário subscritos também deixam de servir, a não
  /// ser com [resetCalendarFeeds] a false.
  Future<void> logoutEverywhere({bool resetCalendarFeeds = true}) =>
      _send('POST', '/api/auth/logout-all', body: {'resetCalendarFeeds': resetCalendarFeeds});

  /// Os dispositivos com sessão iniciada (o deste vem marcado).
  Future<List<DeviceSession>> getSessions() async => [
    for (final s in await _send('GET', '/api/auth/sessions') as List) DeviceSession.fromJson(s as Map<String, dynamic>),
  ];

  /// Termina a sessão noutro dispositivo.
  Future<void> endSession(String sessionId) => _send('DELETE', '/api/auth/sessions/$sessionId');

  Future<Me> getMe() async => Me.fromJson(await _send('GET', '/api/me'));

  /// Tudo o que o Kubico guarda sobre esta conta, num ficheiro JSON (nome sugerido e conteúdo).
  Future<(String, Uint8List)> exportAccount() async {
    final response = await _execute('GET', '/api/account/export');
    final disposition = response.headers['content-disposition'] ?? '';
    final name = RegExp(r'filename="?([^";]+)"?').firstMatch(disposition)?.group(1) ?? 'kubico-dados.json';
    return (name, response.bodyBytes);
  }

  /// Apaga a conta (confirma com a palavra-passe).
  Future<void> deleteAccount(String password) => _send('DELETE', '/api/account', body: {'password': password});

  /// O que acontece a cada casa se a conta for apagada (quem fica a administrar, ou se é preciso passar antes).
  Future<List<AccountDeletionHousehold>> getAccountDeletion() async => [
    for (final h in await _send('GET', '/api/account/deletion') as List)
      AccountDeletionHousehold.fromJson(h as Map<String, dynamic>),
  ];

  // --- Agregados ---

  /// Cria a casa; com [template], já vem com as listas, tarefas e recompensas desse modelo.
  Future<HouseholdSummary> createHousehold(String name, {String? template}) async =>
      HouseholdSummary.fromJson(await _send('POST', '/api/households', body: {'name': name, 'template': ?template}));

  /// A língua da conta: os avisos (na app e no telemóvel) passam a chegar nela.
  /// Muda a palavra-passe (com a atual). As outras sessões terminam.
  Future<void> changePassword(String currentPassword, String newPassword) =>
      _send('PUT', '/api/account/password', body: {'currentPassword': currentPassword, 'newPassword': newPassword});

  Future<User> setLanguage(String language) async =>
      User.fromJson(await _send('PUT', '/api/account/language', body: {'language': language}));

  Future<List<HouseholdTemplate>> getHouseholdTemplates() async => [
    for (final t in await _send('GET', '/api/household-templates') as List)
      HouseholdTemplate.fromJson(t as Map<String, dynamic>),
  ];

  Future<HouseholdDetails> getHousehold(String householdId) async =>
      HouseholdDetails.fromJson(await _send('GET', '/api/households/$householdId'));

  /// Um convite com este papel. [maxUses]: quantas pessoas podem entrar com ele (por omissão, uma).
  /// [accessUntil]: só para convidados, a hora a que quem entrar com ele sai da casa.
  Future<Invite> createInvite(String householdId, HouseholdRole role, {int? maxUses, DateTime? accessUntil}) async =>
      Invite.fromJson(
        await _send(
          'POST',
          '/api/households/$householdId/invites',
          body: {'role': role.apiValue, 'maxUses': ?maxUses, 'accessUntil': ?accessUntil?.toUtc().toIso8601String()},
        ),
      );

  /// Os convites que ainda servem (só para quem gere os membros).
  Future<List<Invite>> getInvites(String householdId) async => [
    for (final i in await _send('GET', '/api/households/$householdId/invites') as List)
      Invite.fromJson(i as Map<String, dynamic>),
  ];

  /// Anula um convite: deixa de servir já.
  Future<void> revokeInvite(String householdId, String code) =>
      _send('DELETE', '/api/households/$householdId/invites/${Uri.encodeComponent(code)}');

  Future<InvitePreview> previewInvite(String code) async => InvitePreview.fromJson(
    await _send('GET', '/api/invites/${Uri.encodeComponent(code.trim())}') as Map<String, dynamic>,
  );

  Future<HouseholdSummary> acceptInvite(String code) async =>
      HouseholdSummary.fromJson(await _send('POST', '/api/invites/${Uri.encodeComponent(code.trim())}/accept'));

  // --- Ajuda ---

  /// "Reportar um problema" ou "Sugerir uma ideia".
  Future<void> sendFeedback(FeedbackKind kind, String message, {String? householdId}) =>
      _send('POST', '/api/feedback', body: {'kind': kind.apiValue, 'message': message, 'householdId': ?householdId});

  /// As mensagens recebidas (só para quem mantém o Kubico).
  Future<List<FeedbackItem>> getFeedback() async => [
    for (final f in await _send('GET', '/api/feedback') as List) FeedbackItem.fromJson(f as Map<String, dynamic>),
  ];

  // --- Membros e perfis de criança ---

  /// As ausências que ainda não acabaram.
  Future<HouseholdPermissions> getPermissions(String householdId) async =>
      HouseholdPermissions.fromJson(await _send('GET', '/api/households/$householdId/permissions'));

  Future<HouseholdPermissions> savePermissions(String householdId, List<RolePermissions> roles) async =>
      HouseholdPermissions.fromJson(
        await _send(
          'PUT',
          '/api/households/$householdId/permissions',
          body: {
            'roles': [for (final r in roles) r.toJson()],
          },
        ),
      );

  /// O ecrã Hoje num só pedido (F4-19): a casa, as ausências e, das áreas que a pessoa vê, as tarefas, o calendário
  /// de hoje e amanhã, as listas e as recompensas (null nas que não vê).
  ///
  /// Com [shared] (o painel de cozinha), nem os eventos privados de quem tem a sessão vêm por inteiro.
  Future<TodayBundle> getToday(String householdId, {bool shared = false}) async {
    final query = shared ? '?audience=household' : '';
    final json = await _send('GET', '/api/households/$householdId/today$query') as Map<String, dynamic>;
    final chores = json['chores'];
    final calendar = json['calendar'];
    final lists = json['lists'];
    final rewards = json['rewards'];
    final notes = json['notes'];
    final payments = json['payments'];
    final wall = json['wall'];
    final checkIns = json['checkIns'];
    final medications = json['medications'];
    final savings = json['savings'];
    final school = json['school'];
    final pets = json['pets'];
    final polls = json['polls'];
    final memories = json['memories'];
    return TodayBundle(
      meetingDue: json['meetingDue'] as bool? ?? false,
      pantry: [for (final i in json['pantry'] as List? ?? const []) PantryItem.fromJson(i as Map<String, dynamic>)],
      meters: [for (final m in json['meters'] as List? ?? const []) MeterDue.fromJson(m as Map<String, dynamic>)],
      care: [for (final s in json['care'] as List? ?? const []) CareStay.fromJson(s as Map<String, dynamic>)],
      checkIns: checkIns == null ? null : _readable(checkIns, CheckIn.fromJson),
      medications: medications == null ? null : _readable(medications, DoseInfo.fromJson),
      school: school == null ? null : _readable(school, Student.fromJson),
      polls: polls == null ? null : _readable(polls, Poll.fromJson),
      memories: memories == null ? null : _readable(memories, WallPost.fromJson),
      pets: pets == null ? null : _readable(pets, Pet.fromJson),
      savings: savings == null ? null : _readable(savings, SavingsGoal.fromJson),
      wall: wall == null ? null : WallPage.fromJson(wall as Map<String, dynamic>),
      notes: notes == null ? null : _readable(notes, HouseNote.fromJson),
      payments: payments == null ? null : _readable(payments, DuePayment.fromJson),
      details: HouseholdDetails.fromJson(json['household']),
      absences: [for (final a in json['absences'] as List) MemberAbsence.fromJson(a as Map<String, dynamic>)],
      chores: chores == null ? null : _readable(chores, Chore.fromJson),
      calendar: calendar == null ? null : CalendarRange.fromJson(calendar as Map<String, dynamic>),
      lists: lists == null ? null : _readable(lists, ShoppingList.fromJson),
      rewards: rewards == null ? null : RewardsOverview.fromJson(rewards as Map<String, dynamic>),
    );
  }

  Future<List<MemberAbsence>> getAbsences(String householdId) async => [
    for (final a in await _send('GET', '/api/households/$householdId/absences') as List)
      MemberAbsence.fromJson(a as Map<String, dynamic>),
  ];

  Future<MemberAbsence> createAbsence(
    String householdId, {
    required String userId,
    required DateTime start,
    required DateTime end,
    String? reason,
  }) async => MemberAbsence.fromJson(
    await _send(
      'POST',
      '/api/households/$householdId/absences',
      body: {
        'userId': userId,
        'startDate': apiDate(start),
        'endDate': apiDate(end),
        if (reason != null && reason.trim().isNotEmpty) 'reason': reason.trim(),
      },
    ) as Map<String, dynamic>,
  );

  Future<void> deleteAbsence(String householdId, String absenceId) =>
      _send('DELETE', '/api/households/$householdId/absences/$absenceId');

  Future<Member> updateMemberRole(String householdId, String userId, HouseholdRole role) async => Member.fromJson(
    await _send('PUT', '/api/households/$householdId/members/$userId/role', body: {'role': role.apiValue})
        as Map<String, dynamic>,
  );

  /// Marca, muda ou tira (null) o fim do acesso de um convidado.
  Future<Member> setAccessUntil(String householdId, String userId, DateTime? until) async => Member.fromJson(
    await _send(
      'PUT',
      '/api/households/$householdId/members/$userId/access-until',
      body: {'until': until?.toUtc().toIso8601String()},
    ) as Map<String, dynamic>,
  );

  /// Tira alguém da casa (só administradores). Um perfil de criança é apagado.
  Future<void> removeMember(String householdId, String userId) =>
      _send('DELETE', '/api/households/$householdId/members/$userId');

  /// Sai da casa. Se for o último membro com conta, a casa é apagada.
  Future<void> leaveHousehold(String householdId) => _send('POST', '/api/households/$householdId/leave');

  /// Passa a administração: a outra pessoa fica administradora e quem passa fica adulto.
  Future<void> transferAdmin(String householdId, String userId) =>
      _send('POST', '/api/households/$householdId/transfer-admin', body: {'userId': userId});

  Future<Member> createChildProfile(String householdId, {required String name, required String pin}) async =>
      Member.fromJson(
        await _send('POST', '/api/households/$householdId/children', body: {'displayName': name, 'pin': pin})
            as Map<String, dynamic>,
      );

  /// Muda o nome de um perfil de criança (a data de nascimento vai com ele: o pedido substitui as duas).
  Future<Member> updateChild(String householdId, String userId, {required String name, DateTime? birthDate}) async =>
      Member.fromJson(
        await _send(
          'PUT',
          '/api/households/$householdId/children/$userId',
          body: {'displayName': name, 'birthDate': birthDate == null ? null : apiDate(birthDate)},
        ) as Map<String, dynamic>,
      );

  /// Muda o meu nome (o que os outros membros veem).
  /// O emoji do avatar (F4-03); null volta à inicial.
  Future<void> setAvatar(String? emoji) => _send('PUT', '/api/account/avatar', body: {'emoji': emoji});

  /// A fotografia de perfil (sem metadados no servidor); devolve a conta com a versão nova.
  Future<User> uploadProfilePhoto(Uint8List bytes, String name) async => User.fromJson(
    await _send('PUT', '/api/account/photo', upload: (field: 'photo', bytes: bytes, filename: name, fields: const {}))
        as Map<String, dynamic>,
  );

  Future<void> deleteProfilePhoto() => _send('DELETE', '/api/account/photo');

  /// A fotografia de alguém da mesma casa.
  Future<Uint8List> getUserPhoto(String userId) async => (await _execute('GET', '/api/users/$userId/photo')).bodyBytes;

  Future<User> changeName(String name) async =>
      User.fromJson(await _send('PUT', '/api/account/name', body: {'displayName': name}) as Map<String, dynamic>);

  Future<void> setChildPin(String householdId, String userId, String pin) =>
      _send('PUT', '/api/households/$householdId/children/$userId/pin', body: {'pin': pin});

  /// Termina as sessões de um perfil de criança em todos os aparelhos.
  Future<void> signOutChild(String householdId, String userId) =>
      _send('POST', '/api/households/$householdId/children/$userId/sign-out');

  /// O código da família, com que as crianças entram nos seus perfis (é criado no primeiro pedido).
  Future<String> getFamilyCode(String householdId) async =>
      (await _send('POST', '/api/households/$householdId/family-code') as Map<String, dynamic>)['code'] as String;

  /// O código atual deixa de servir; devolve um novo.
  Future<String> renewFamilyCode(String householdId) async {
    await _send('DELETE', '/api/households/$householdId/family-code');
    return getFamilyCode(householdId);
  }

  Future<List<ChildProfileOption>> childProfiles(String familyCode) async => [
    for (final p in await _send('POST', '/api/auth/child/profiles', body: {'familyCode': familyCode}) as List)
      ChildProfileOption.fromJson(p as Map<String, dynamic>),
  ];

  Future<AuthResult> childLogin(String familyCode, String userId, String pin) async => AuthResult.fromJson(
    await _send('POST', '/api/auth/child/login', body: {'familyCode': familyCode, 'userId': userId, 'pin': pin}),
  );

  // --- Listas de compras ---

  Future<List<ShoppingList>> getLists(String householdId) async =>
      _readable(await _send('GET', '/api/households/$householdId/lists'), ShoppingList.fromJson);

  /// Com [items] (de uma lista-modelo), a lista nasce já com esses artigos; repetir com o mesmo [id] não duplica.
  Future<ShoppingList> createList(String householdId, String name, {String? id, List<TemplateItem>? items}) async =>
      ShoppingList.fromJson(
        await _send(
          'POST',
          '/api/households/$householdId/lists',
          body: {
            'name': name,
            'id': ?id,
            if (items != null) 'items': [for (final i in items) i.toJson()],
          },
        ),
      );

  Future<ListTemplates> getListTemplates(String householdId) async =>
      ListTemplates.fromJson(await _send('GET', '/api/households/$householdId/list-templates'));

  /// Guarda a lista [listId], com os artigos que tem agora, para voltar a usar.
  Future<void> saveListTemplate(
    String householdId, {
    required String id,
    required String name,
    required String listId,
  }) => _send('POST', '/api/households/$householdId/list-templates', body: {'id': id, 'name': name, 'listId': listId});

  Future<void> deleteListTemplate(String householdId, String templateId) =>
      _send('DELETE', '/api/households/$householdId/list-templates/$templateId');

  Future<void> deleteList(String householdId, String listId) =>
      _send('DELETE', '/api/households/$householdId/lists/$listId');

  // Casa (F4-07, F4-08, F4-12, F4-13).

  String _home(String householdId) => '/api/households/$householdId/home';

  Future<HomeOverview> getHome(String householdId) async =>
      HomeOverview.fromJson(await _send('GET', _home(householdId)) as Map<String, dynamic>);

  Future<void> saveHomeSettings(String householdId, {required bool irsReminders}) =>
      _send('PUT', '${_home(householdId)}/settings', body: {'irsReminders': irsReminders});

  Future<void> addHouseNote(String householdId, String text) =>
      _send('POST', '${_home(householdId)}/notes', body: {'text': text});

  Future<void> deleteHouseNote(String householdId, String noteId) =>
      _send('DELETE', '${_home(householdId)}/notes/$noteId');

  /// Cria ([id] null) ou muda um equipamento.
  Future<void> saveAppliance(String householdId, Map<String, dynamic> body, {String? id}) =>
      _send(id == null ? 'POST' : 'PUT', '${_home(householdId)}/appliances${id == null ? '' : '/$id'}', body: body);

  Future<void> deleteAppliance(String householdId, String id) =>
      _send('DELETE', '${_home(householdId)}/appliances/$id');

  Future<void> maintenanceDone(String householdId, String applianceId, String taskId) =>
      _send('POST', '${_home(householdId)}/appliances/$applianceId/maintenance/$taskId/done');

  Future<void> saveDocument(String householdId, Map<String, dynamic> body, {String? id}) =>
      _send(id == null ? 'POST' : 'PUT', '${_home(householdId)}/documents${id == null ? '' : '/$id'}', body: body);

  /// O número de um documento (só para o dono e quem gere a Casa; não se guarda no aparelho).
  Future<String?> getDocumentNumber(String householdId, String id) async =>
      (await _send('GET', '${_home(householdId)}/documents/$id/number') as Map<String, dynamic>)['number'] as String?;

  Future<void> deleteDocument(String householdId, String id) => _send('DELETE', '${_home(householdId)}/documents/$id');

  Future<void> saveContact(String householdId, Map<String, dynamic> body, {String? id}) =>
      _send(id == null ? 'POST' : 'PUT', '${_home(householdId)}/contacts${id == null ? '' : '/$id'}', body: body);

  Future<void> deleteContact(String householdId, String id) => _send('DELETE', '${_home(householdId)}/contacts/$id');

  /// Junta um PDF ou uma imagem a um equipamento ou documento.
  Future<void> uploadHomeFile(String householdId, String ownerId, Uint8List bytes, String name) => _send(
    'POST',
    '${_home(householdId)}/files?ownerId=$ownerId',
    upload: (field: 'file', bytes: bytes, filename: name, fields: const {}),
  );

  Future<void> deleteHomeFile(String householdId, String fileId) =>
      _send('DELETE', '${_home(householdId)}/files/$fileId');

  Future<Uint8List> getHomeFile(String householdId, String fileId) async =>
      (await _execute('GET', '${_home(householdId)}/files/$fileId')).bodyBytes;

  // Casa inteligente (F4-16c).

  String _smart(String householdId) => '/api/households/$householdId/smart-home';

  Future<SmartHome> getSmartHome(String householdId) async =>
      SmartHome.fromJson(await _send('GET', _smart(householdId)) as Map<String, dynamic>);

  Future<SmartHome> connectSmartHome(String householdId, String baseUrl, String token) async => SmartHome.fromJson(
    await _send('PUT', '${_smart(householdId)}/connection', body: {'baseUrl': baseUrl, 'token': token})
        as Map<String, dynamic>,
  );

  Future<void> disconnectSmartHome(String householdId) => _send('DELETE', '${_smart(householdId)}/connection');

  Future<SmartHome> checkSmartHome(String householdId) async =>
      SmartHome.fromJson(await _send('POST', '${_smart(householdId)}/check') as Map<String, dynamic>);

  Future<List<SmartHomeEntity>> getSmartHomeEntities(String householdId) async => [
    for (final e in await _send('GET', '${_smart(householdId)}/entities') as List<dynamic>)
      SmartHomeEntity.fromJson(e as Map<String, dynamic>),
  ];

  Future<void> saveSmartHomeRule(String householdId, SmartHomeRule rule, {bool isNew = false}) =>
      _send(isNew ? 'POST' : 'PUT', '${_smart(householdId)}/rules${isNew ? '' : '/${rule.id}'}', body: rule.toJson());

  Future<void> deleteSmartHomeRule(String householdId, String ruleId) =>
      _send('DELETE', '${_smart(householdId)}/rules/$ruleId');

  // Assistente (F4-24).

  Future<AssistantStatus> getAssistant(String householdId) async =>
      AssistantStatus.fromJson(await _send('GET', '/api/households/$householdId/assistant') as Map<String, dynamic>);

  /// Pede propostas ao assistente: uma frase e/ou um ficheiro (fotografia de um talão ou PDF).
  Future<AssistantProposal> askAssistant(
    String householdId, {
    String? text,
    Uint8List? file,
    String? mediaType,
  }) async => AssistantProposal.fromJson(
    await _send(
      'POST',
      '/api/households/$householdId/assistant',
      body: {
        if (text != null && text.trim().isNotEmpty) 'text': text.trim(),
        if (file != null) 'fileBase64': base64Encode(file),
        'mediaType': ?mediaType,
      },
      timeout: assistantTimeout,
      timeoutMessage: 'O assistente demorou demasiado. Tenta com menos páginas ou um pedido mais curto.'.tr,
    ) as Map<String, dynamic>,
  );

  Future<void> saveAssistantSettings(String householdId, {required bool enabled}) =>
      _send('PUT', '/api/households/$householdId/assistant/settings', body: {'enabled': enabled});

  // Despesas (F4-10).

  Future<ExpensesOverview> getExpenses(String householdId) async =>
      ExpensesOverview.fromJson(await _send('GET', '/api/households/$householdId/expenses') as Map<String, dynamic>);

  /// [newId]: o id da despesa nova, para repetir o pedido não a duplicar.
  Future<void> saveExpense(String householdId, ExpenseDraft draft, {String? expenseId, String? newId}) => _send(
    expenseId == null ? 'POST' : 'PUT',
    '/api/households/$householdId/expenses${expenseId == null ? '' : '/$expenseId'}',
    body: {...draft.toJson(), if (expenseId == null) 'id': ?newId},
  );

  Future<void> deleteExpense(String householdId, String id) =>
      _send('DELETE', '/api/households/$householdId/expenses/$id');

  Future<void> deleteSettlement(String householdId, String id) =>
      _send('DELETE', '/api/households/$householdId/settlements/$id');

  Future<void> createSettlement(String householdId, ExpenseTransfer transfer, DateTime date, {String? id}) => _send(
    'POST',
    '/api/households/$householdId/settlements',
    body: {
      'fromUserId': transfer.fromUserId,
      'toUserId': transfer.toUserId,
      'amountCents': transfer.amountCents,
      'date': apiDate(date),
      'id': ?id,
    },
  );

  // Pagamentos que se repetem (fase 5E).

  String _paymentsPath(String householdId) => '/api/households/$householdId/payments';

  String _duePath(String householdId, String paymentId, DateTime due) =>
      '${_paymentsPath(householdId)}/$paymentId/occurrences/${apiDate(due)}';

  Future<PaymentsOverview> getPayments(String householdId) async =>
      PaymentsOverview.fromJson(await _send('GET', _paymentsPath(householdId)) as Map<String, dynamic>);

  /// [newId]: o id do pagamento novo, para repetir o pedido não o duplicar.
  Future<void> savePayment(String householdId, PaymentDraft draft, {String? paymentId, String? newId}) => _send(
    paymentId == null ? 'POST' : 'PUT',
    '${_paymentsPath(householdId)}${paymentId == null ? '' : '/$paymentId'}',
    body: {...draft.toJson(), if (paymentId == null) 'id': ?newId},
  );

  /// Com pagamentos feitos, termina (fica o histórico); sem nenhum, ou já terminado, apaga-se.
  Future<void> deletePayment(String householdId, String paymentId) =>
      _send('DELETE', '${_paymentsPath(householdId)}/$paymentId');

  Future<List<PaymentHistoryEntry>> getPaymentHistory(String householdId, String paymentId) async => [
    for (final h in await _send('GET', '${_paymentsPath(householdId)}/$paymentId/history') as List)
      PaymentHistoryEntry.fromJson(h as Map<String, dynamic>),
  ];

  /// Dá um vencimento como pago. Repetir com o mesmo [requestId] devolve o mesmo, sem pagar duas vezes.
  Future<PaidReceipt> payPayment(
    String householdId,
    String paymentId,
    DateTime due, {
    required String requestId,
    int? amountCents,
    DateTime? paidOn,
    String? paidByUserId,
  }) async => PaidReceipt.fromJson(
    await _send(
      'POST',
      '${_duePath(householdId, paymentId, due)}/pay',
      body: {
        'requestId': requestId,
        'amountCents': amountCents,
        'paidOn': paidOn == null ? null : apiDate(paidOn),
        'paidByUserId': paidByUserId,
      },
    ) as Map<String, dynamic>,
  );

  Future<void> undoPayment(String householdId, String paymentId, DateTime due) =>
      _send('DELETE', '${_duePath(householdId, paymentId, due)}/pay');

  Future<void> unskipPayment(String householdId, String paymentId, DateTime due) =>
      _send('DELETE', '${_duePath(householdId, paymentId, due)}/skip');

  /// Desta vez não houve nada a pagar.
  Future<void> skipPayment(String householdId, String paymentId, DateTime due) =>
      _send('POST', '${_duePath(householdId, paymentId, due)}/skip');

  /// Dá como pago tudo o que já devia ter saído sozinho da conta.
  Future<void> confirmPayments(String householdId) => _send('POST', '${_paymentsPath(householdId)}/confirm');

  /// A fatura de um vencimento. [reference] null deixa a que lá está; vazia apaga-a.
  Future<void> savePaymentBill(
    String householdId,
    String paymentId,
    DateTime due, {
    int? amountCents,
    String? entity,
    String? reference,
  }) => _send(
    'PUT',
    _duePath(householdId, paymentId, due),
    body: {'amountCents': amountCents, 'entity': entity, 'reference': reference},
  );

  Future<({String entity, String reference})> getPaymentReference(
    String householdId,
    String paymentId,
    DateTime due,
  ) async {
    final json = await _send('GET', '${_duePath(householdId, paymentId, due)}/reference') as Map<String, dynamic>;
    return (entity: json['entity'] as String, reference: json['reference'] as String);
  }

  // Refeições (F4-09).

  Future<List<Recipe>> getRecipes(String householdId) async =>
      _readable(await _send('GET', '/api/households/$householdId/recipes'), Recipe.fromJson);

  /// Cria a receita ou, com [recipeId], muda-a.
  Future<Recipe> saveRecipe(String householdId, RecipeDraft draft, {String? recipeId}) async => Recipe.fromJson(
    await _send(
      recipeId == null ? 'POST' : 'PUT',
      '/api/households/$householdId/recipes${recipeId == null ? '' : '/$recipeId'}',
      body: draft.toJson(),
    ),
  );

  Future<void> deleteRecipe(String householdId, String recipeId) =>
      _send('DELETE', '/api/households/$householdId/recipes/$recipeId');

  Future<List<MealPlanEntry>> getMealPlan(String householdId, DateTime from, DateTime to) async => _readable(
    await _send('GET', '/api/households/$householdId/meals?from=${apiDate(from)}&to=${apiDate(to)}'),
    MealPlanEntry.fromJson,
  );

  /// Põe uma receita ou um texto num dia; sem os dois, o dia fica vazio.
  Future<MealPlanEntry> saveMeal(
    String householdId,
    DateTime date,
    MealSlot slot, {
    String? recipeId,
    String? text,
  }) async => MealPlanEntry.fromJson(
    await _send(
      'PUT',
      '/api/households/$householdId/meals/${apiDate(date)}/${slot.apiValue}',
      body: {'recipeId': ?recipeId, 'text': ?text},
    ),
  );

  Future<Pantry> getPantry(String householdId) async =>
      Pantry.fromJson(await _send('GET', '/api/households/$householdId/pantry/') as Map<String, dynamic>);

  Future<void> addToPantry(String householdId, List<PantryItem> items) => _send(
    'POST',
    '/api/households/$householdId/pantry/',
    body: {
      'items': [for (final i in items) i.toJson()],
    },
  );

  Future<void> savePantryItem(String householdId, PantryItem item) =>
      _send('PUT', '/api/households/$householdId/pantry/${item.id}', body: item.toJson());

  Future<void> deletePantryItem(String householdId, String itemId) =>
      _send('DELETE', '/api/households/$householdId/pantry/$itemId');

  /// O que está a acabar vai para a lista. Devolve os nomes que foram.
  Future<List<String>> pantryToList(String householdId, String listId, List<String> ids) async {
    final json = await _send(
      'POST',
      '/api/households/$householdId/pantry/to-list',
      body: {'listId': listId, 'ids': ids},
    ) as Map<String, dynamic>;
    return (json['names'] as List).cast<String>();
  }

  /// Os ingredientes das receitas planeadas entre dois dias vão para a lista. Devolve os nomes que foram e os que não
  /// foram por já haver em casa.
  Future<({List<String> names, List<String> atHome})> mealsToList(
    String householdId,
    DateTime from,
    DateTime to,
    String listId,
  ) async {
    final json = await _send(
      'POST',
      '/api/households/$householdId/meals/to-list',
      body: {'from': apiDate(from), 'to': apiDate(to), 'listId': listId},
    ) as Map<String, dynamic>;
    return (
      names: (json['names'] as List).cast<String>(),
      atHome: (json['atHome'] as List? ?? const []).cast<String>(),
    );
  }

  /// "Costumas comprar" e a ordem das categorias aprendida nesta lista (F4-22).
  Future<ShoppingInsights> getShoppingInsights(String householdId, String listId) async => ShoppingInsights.fromJson(
    await _send('GET', '/api/households/$householdId/lists/$listId/insights') as Map<String, dynamic>,
  );

  Future<List<RecurringItem>> getRecurringItems(String householdId, String listId) async =>
      _readable(await _send('GET', '/api/households/$householdId/lists/$listId/recurring'), RecurringItem.fromJson);

  Future<RecurringItem> createRecurringItem(
    String householdId,
    String listId, {
    required String name,
    required int intervalDays,
    String? quantity,
    String? category,
  }) async => RecurringItem.fromJson(
    await _send(
      'POST',
      '/api/households/$householdId/lists/$listId/recurring',
      body: {'name': name, 'intervalDays': intervalDays, 'quantity': ?quantity, 'category': ?category},
    ),
  );

  Future<void> deleteRecurringItem(String householdId, String listId, String id) =>
      _send('DELETE', '/api/households/$householdId/lists/$listId/recurring/$id');

  Future<List<ShoppingItem>> getItems(String householdId, String listId) async =>
      _readable(await _send('GET', _itemsPath(householdId, listId)), ShoppingItem.fromJson);

  /// [id] é gerado na app quando o artigo foi criado sem rede: reenviar não o duplica.
  Future<ShoppingItem> addItem(
    String householdId,
    String listId, {
    String? id,
    required String name,
    String? quantity,
    String? category,
    String? barcode,
  }) async => ShoppingItem.fromJson(
    await _send(
      'POST',
      _itemsPath(householdId, listId),
      body: {
        'id': ?id,
        'name': name,
        if (quantity != null && quantity.isNotEmpty) 'quantity': quantity,
        if (category != null && category.isNotEmpty) 'category': category,
        'barcode': ?barcode,
      },
    ),
  );

  /// O produto deste código de barras, ou null quando não o conhecemos.
  Future<Product?> lookupProduct(String householdId, String barcode) async {
    try {
      return Product.fromJson(await _send('GET', '/api/households/$householdId/products/$barcode'));
    } on ApiException catch (e) {
      if (e.statusCode == 404) return null;
      rethrow;
    }
  }

  Future<ShoppingItem> setItemChecked(String householdId, String listId, String itemId, bool isChecked) async =>
      ShoppingItem.fromJson(
        await _send('PATCH', '${_itemsPath(householdId, listId)}/$itemId', body: {'isChecked': isChecked}),
      );

  Future<void> deleteItem(String householdId, String listId, String itemId) =>
      _send('DELETE', '${_itemsPath(householdId, listId)}/$itemId');

  /// A ordem nova dos artigos de uma lista (os ids pela ordem em que aparecem).
  Future<void> reorderItems(String householdId, String listId, List<String> itemIds) =>
      _send('PUT', '/api/households/$householdId/lists/$listId/items/order', body: {'ids': itemIds});

  /// A ordem nova das listas da casa.
  Future<void> reorderLists(String householdId, List<String> listIds) =>
      _send('PUT', '/api/households/$householdId/lists/order', body: {'ids': listIds});

  Future<void> clearChecked(String householdId, String listId) =>
      _send('POST', '${_itemsPath(householdId, listId)}/clear-checked');

  // --- Tarefas ---

  Future<List<Chore>> getChores(String householdId) async =>
      _readable(await _send('GET', '/api/households/$householdId/chores'), Chore.fromJson);

  Future<Chore> createChore(String householdId, ChoreDraft draft, {String? id}) async =>
      Chore.fromJson(await _send('POST', '/api/households/$householdId/chores', body: {...draft.toJson(), 'id': ?id}));

  Future<Chore> updateChore(String householdId, String choreId, ChoreDraft draft) async =>
      Chore.fromJson(await _send('PUT', '/api/households/$householdId/chores/$choreId', body: draft.toJson()));

  Future<void> deleteChore(String householdId, String choreId) =>
      _send('DELETE', '/api/households/$householdId/chores/$choreId');

  /// Conclui a tarefa e devolve a versão atualizada, os pontos ganhos e o registo do histórico (para desfazer). [photoId]: a foto de prova já enviada.
  /// [doneByUserId]: quem gere as tarefas diz quem a fez (é para essa pessoa que vão os pontos).
  Future<CompletedChore> completeChore(
    String householdId,
    String choreId, {
    String? photoId,
    String? doneByUserId,
  }) async {
    final body = {'photoId': ?photoId, 'doneByUserId': ?doneByUserId};
    final json = await _send(
      'POST',
      '/api/households/$householdId/chores/$choreId/complete',
      body: body.isEmpty ? null : body,
    ) as Map<String, dynamic>;
    return (
      chore: Chore.fromJson(json['chore'] as Map<String, dynamic>),
      points: json['pointsEarned'] as int,
      activityId: json['activityId'] as int?,
    );
  }

  /// O orçamento de um mês (por omissão, o corrente).
  Future<BudgetMonth> getBudget(String householdId, {DateTime? month}) async {
    final query = month == null ? '' : '?month=${month.year}-${month.month.toString().padLeft(2, '0')}';
    return BudgetMonth.fromJson(
      await _send('GET', '/api/households/$householdId/budget$query') as Map<String, dynamic>,
    );
  }

  /// Os limites por mês (null ou 0 tira o limite).
  Future<void> saveBudgetLimits(String householdId, Map<SpendingCategory, int?> limits) => _send(
    'PUT',
    '/api/households/$householdId/budget/limits',
    body: {
      'limits': [
        for (final e in limits.entries) {'category': e.key.wire, 'monthlyCents': e.value},
      ],
    },
  );

  Future<List<SavingsGoal>> getSavings(String householdId) async => [
    for (final g in await _send('GET', '/api/households/$householdId/savings') as List)
      SavingsGoal.fromJson(g as Map<String, dynamic>),
  ];

  /// Cria (com [id]) ou muda um objetivo de poupança.
  Future<void> saveSavingsGoal(
    String householdId, {
    required String id,
    required bool isNew,
    required String name,
    required int targetCents,
    String? ownerUserId,
    DateTime? deadline,
  }) => _send(
    isNew ? 'POST' : 'PUT',
    '/api/households/$householdId/savings${isNew ? '' : '/$id'}',
    body: {
      'id': id,
      'name': name,
      'targetCents': targetCents,
      'ownerUserId': ownerUserId,
      'deadline': deadline == null ? null : apiDate(deadline),
    },
  );

  Future<void> deleteSavingsGoal(String householdId, String id) =>
      _send('DELETE', '/api/households/$householdId/savings/$id');

  /// Pôr (positivo) ou tirar (negativo) dinheiro de um objetivo.
  Future<void> addSavingsMovement(
    String householdId,
    String goalId, {
    required String id,
    required int amountCents,
    String? note,
  }) => _send(
    'POST',
    '/api/households/$householdId/savings/$goalId/movements',
    body: {'id': id, 'amountCents': amountCents, 'note': note},
  );

  // --- Quem trata do quê e a reunião da semana ---

  // --- Fica com as crianças ---

  Future<Care> getCare(String householdId) async =>
      Care.fromJson(await _send('GET', '/api/households/$householdId/care') as Map<String, dynamic>);

  Future<void> saveCareInfo(String householdId, CareInfo info) =>
      _send('PUT', '/api/households/$householdId/care/info', body: info.toJson());

  Future<void> saveStay(String householdId, CareStay stay, {required bool isNew}) => _send(
    isNew ? 'POST' : 'PUT',
    '/api/households/$householdId/care/stays${isNew ? '' : '/${stay.id}'}',
    body: stay.toJson(),
  );

  Future<void> deleteStay(String householdId, String id) =>
      _send('DELETE', '/api/households/$householdId/care/stays/$id');

  /// Um convite para quem fica: entra como convidado, já ligado à marcação, e sai quando ela acabar.
  Future<Invite> inviteCaregiver(String householdId, String stayId) async => Invite.fromJson(
    await _send('POST', '/api/households/$householdId/care/stays/$stayId/invite') as Map<String, dynamic>,
  );

  /// A folha. Nunca fica guardada no aparelho (ver `ResponseCache`).
  Future<CareSheet> getCareSheet(String householdId, String stayId) async => CareSheet.fromJson(
    await _send('GET', '/api/households/$householdId/care/stays/$stayId/sheet') as Map<String, dynamic>,
  );

  // --- Calendários de fora ---

  Future<List<OutsideCalendar>> getOutsideCalendars(String householdId) async => [
    for (final c in await _send('GET', '/api/households/$householdId/outside-calendars') as List)
      OutsideCalendar.fromJson(c as Map<String, dynamic>),
  ];

  /// Junta ou muda um calendário de fora; ao mudar, [url] a null deixa o que lá está.
  Future<void> saveOutsideCalendar(
    String householdId, {
    required String id,
    required bool isNew,
    required String name,
    String? url,
    String? memberUserId,
    EventVisibility visibility = EventVisibility.household,
  }) => _send(
    isNew ? 'POST' : 'PUT',
    '/api/households/$householdId/outside-calendars${isNew ? '' : '/$id'}',
    body: {'id': id, 'name': name, 'url': ?url, 'memberUserId': memberUserId, 'visibility': visibility.apiValue},
  );

  Future<void> refreshOutsideCalendar(String householdId, String id) =>
      _send('POST', '/api/households/$householdId/outside-calendars/$id/refresh');

  Future<void> deleteOutsideCalendar(String householdId, String id) =>
      _send('DELETE', '/api/households/$householdId/outside-calendars/$id');

  Future<Responsibilities> getResponsibilities(String householdId) async => Responsibilities.fromJson(
    await _send('GET', '/api/households/$householdId/responsibilities/') as Map<String, dynamic>,
  );

  /// Muda quem trata de um assunto; null: ninguém em especial.
  Future<void> assignTopic(String householdId, Responsibility topic, String? userId) => topic.id == null
      ? _send(
          'PUT',
          '/api/households/$householdId/responsibilities/topics/${topic.topic.apiValue}',
          body: {'userId': userId},
        )
      : _send(
          'PUT',
          '/api/households/$householdId/responsibilities/${topic.id}',
          body: {'title': topic.title, 'userId': userId},
        );

  Future<void> createTopic(String householdId, {required String id, required String title, String? userId}) => _send(
    'POST',
    '/api/households/$householdId/responsibilities/',
    body: {'id': id, 'title': title, 'userId': userId},
  );

  Future<void> deleteTopic(String householdId, String id) =>
      _send('DELETE', '/api/households/$householdId/responsibilities/$id');

  Future<WeeklyMeeting> getMeeting(String householdId) async =>
      WeeklyMeeting.fromJson(await _send('GET', '/api/households/$householdId/meeting/') as Map<String, dynamic>);

  Future<void> finishMeeting(String householdId, DateTime weekOf, String notes) =>
      _send('PUT', '/api/households/$householdId/meeting/', body: {'weekOf': apiDate(weekOf), 'notes': notes});

  /// O dia e a hora do lembrete da reunião; null desliga-o.
  Future<void> saveMeetingReminder(String householdId, MeetingReminder? reminder) => _send(
    'PUT',
    '/api/households/$householdId/meeting/reminder',
    body: {
      'day': reminder == null ? null : WeeklyMeeting.weekdayToApi(reminder.weekday),
      'at': reminder == null
          ? null
          : '${'${reminder.hour}'.padLeft(2, '0')}:${'${reminder.minute}'.padLeft(2, '0')}:00',
    },
  );

  String _polls(String householdId) => '/api/households/$householdId/polls';

  /// As votações da casa: as abertas e as últimas fechadas.
  /// Procura em tudo o que esta pessoa vê na casa. Um POST: o que se escreve não fica em endereços nem na cópia sem rede.
  Future<({List<SearchHit> hits, bool hasMore})> search(String householdId, String query) async {
    final json =
        await _send('POST', '/api/households/$householdId/search', body: {'query': query}) as Map<String, dynamic>;
    return (
      hits: [for (final h in json['hits'] as List) ?SearchHit.fromJson(h as Map<String, dynamic>)],
      hasMore: json['hasMore'] as bool? ?? false,
    );
  }

  Future<List<Poll>> getPolls(String householdId) async =>
      _readable(await _send('GET', '${_polls(householdId)}/'), Poll.fromJson);

  Future<void> createPoll(
    String householdId, {
    required String id,
    required String question,
    required List<String> options,
    required bool multipleChoice,
    DateTime? closesAt,
  }) => _send(
    'POST',
    '${_polls(householdId)}/',
    body: {
      'id': id,
      'question': question,
      'options': options,
      'multipleChoice': multipleChoice,
      'closesAt': closesAt?.toUtc().toIso8601String(),
    },
  );

  /// Vota (as posições das respostas); vazio tira o voto.
  Future<void> votePoll(String householdId, String pollId, Set<int> choices) => _send(
    'PUT',
    '${_polls(householdId)}/$pollId/vote',
    body: {
      'choices': [...choices],
    },
  );

  Future<void> closePoll(String householdId, String pollId) => _send('POST', '${_polls(householdId)}/$pollId/close');

  Future<void> deletePoll(String householdId, String pollId) => _send('DELETE', '${_polls(householdId)}/$pollId');

  String _meters(String householdId) => '/api/households/$householdId/meters';

  /// Os contadores da casa, com o gasto de cada mês e as leituras.
  Future<List<Meter>> getMeters(String householdId) async =>
      _readable(await _send('GET', '${_meters(householdId)}/'), Meter.fromJson);

  Future<void> saveMeter(String householdId, Meter meter, {required bool isNew}) => _send(
    isNew ? 'POST' : 'PUT',
    isNew ? '${_meters(householdId)}/' : '${_meters(householdId)}/${meter.id}',
    body: {
      'id': meter.id,
      'name': meter.name,
      'kind': meter.kind.wire,
      'registers': meter.registers,
      'unitPrice': meter.unitPrice,
      'reference': meter.reference,
      'phone': meter.phone,
      'notes': meter.notes,
      'nextDue': meter.nextDue == null ? null : apiDate(meter.nextDue!),
      'everyMonths': meter.everyMonths,
    },
  );

  Future<void> deleteMeter(String householdId, String meterId) => _send('DELETE', '${_meters(householdId)}/$meterId');

  Future<void> addMeterReading(String householdId, String meterId, MeterReading reading) => _send(
    'POST',
    '${_meters(householdId)}/$meterId/readings',
    body: {'id': reading.id, 'date': apiDate(reading.date), 'values': reading.values, 'isNewMeter': reading.isNewMeter},
  );

  Future<void> deleteMeterReading(String householdId, String meterId, String readingId) =>
      _send('DELETE', '${_meters(householdId)}/$meterId/readings/$readingId');

  String _pets(String householdId) => '/api/households/$householdId/pets';

  /// Os animais da casa, com os cuidados, o que já se fez e as refeições de hoje.
  Future<List<Pet>> getPets(String householdId) async =>
      _readable(await _send('GET', '${_pets(householdId)}/'), Pet.fromJson);

  Future<void> savePet(String householdId, Pet pet, {required bool isNew}) => _send(
    isNew ? 'POST' : 'PUT',
    isNew ? '${_pets(householdId)}/' : '${_pets(householdId)}/${pet.id}',
    body: {
      'id': pet.id,
      'name': pet.name,
      'species': pet.species.wire,
      'breed': pet.breed,
      'birthDate': pet.birthDate == null ? null : apiDate(pet.birthDate!),
      'chip': pet.chip,
      'vetName': pet.vetName,
      'vetPhone': pet.vetPhone,
      'food': pet.food,
      'notes': pet.notes,
      'mealsPerDay': pet.mealsPerDay,
    },
  );

  Future<void> deletePet(String householdId, String petId) => _send('DELETE', '${_pets(householdId)}/$petId');

  /// Marca (ou desmarca) uma refeição de hoje.
  Future<void> feedPet(String householdId, String petId, int number, {required bool fed}) =>
      _send(fed ? 'PUT' : 'DELETE', '${_pets(householdId)}/$petId/meals/$number');

  Future<void> savePetCare(String householdId, String petId, PetCare care, {required bool isNew}) => _send(
    isNew ? 'POST' : 'PUT',
    isNew ? '${_pets(householdId)}/$petId/care' : '${_pets(householdId)}/care/${care.id}',
    body: {
      'id': care.id,
      'kind': care.kind.wire,
      'title': care.title,
      'nextDate': apiDate(care.nextDate),
      'every': care.every,
      'unit': care.unit.wire,
    },
  );

  Future<void> deletePetCare(String householdId, String careId) =>
      _send('DELETE', '${_pets(householdId)}/care/$careId');

  /// Feito: leva a data que se via, para não marcar duas vezes o que outra pessoa já marcou.
  Future<void> completePetCare(String householdId, PetCare care, PetRecord done) => _send(
    'POST',
    '${_pets(householdId)}/care/${care.id}/done',
    body: {
      'id': done.id,
      'due': apiDate(care.nextDate),
      'date': apiDate(done.date),
      'weightGrams': done.weightGrams,
      'notes': done.notes,
    },
  );

  Future<void> addPetRecord(String householdId, String petId, PetRecord record) => _send(
    'POST',
    '${_pets(householdId)}/$petId/records',
    body: {
      'id': record.id,
      'kind': record.kind.wire,
      'title': record.title,
      'date': apiDate(record.date),
      'weightGrams': record.weightGrams,
      'notes': record.notes,
    },
  );

  Future<void> deletePetRecord(String householdId, String recordId) =>
      _send('DELETE', '${_pets(householdId)}/records/$recordId');

  String _school(String householdId) => '/api/households/$householdId/school';

  /// A escola de quem a pessoa vê: a sua e, para os adultos, a das crianças.
  Future<List<Student>> getSchool(String householdId) async => [
    for (final s in await _send('GET', '${_school(householdId)}/') as List) Student.fromJson(s as Map<String, dynamic>),
  ];

  Future<void> saveSchoolCard(String householdId, String userId, SchoolCard card) =>
      _send('PUT', '${_school(householdId)}/$userId/card', body: card.toJson());

  /// Substitui o horário inteiro de [userId].
  Future<void> saveTimetable(String householdId, String userId, List<SchoolLesson> lessons) => _send(
    'PUT',
    '${_school(householdId)}/$userId/lessons',
    body: {
      'lessons': [for (final l in lessons) l.toJson()],
    },
  );

  /// Cria (com [id]) ou muda um trabalho, um teste ou algo a levar.
  Future<void> saveSchoolWork(
    String householdId,
    String userId, {
    required String id,
    required bool isNew,
    required SchoolWorkKind kind,
    required String title,
    required DateTime dueDate,
    String? subject,
    String? notes,
    String? result,
  }) {
    final body = {
      'id': id,
      'kind': kind.wire,
      'title': title,
      'dueDate': apiDate(dueDate),
      'subject': subject,
      'notes': notes,
      'result': result,
    };
    return isNew
        ? _send('POST', '${_school(householdId)}/$userId/work', body: body)
        : _send('PUT', '${_school(householdId)}/work/$id', body: body);
  }

  Future<void> deleteSchoolWork(String householdId, String id) => _send('DELETE', '${_school(householdId)}/work/$id');

  Future<void> markSchoolWork(String householdId, String id, {required bool done}) =>
      _send(done ? 'PUT' : 'DELETE', '${_school(householdId)}/work/$id/done');

  String _health(String householdId) => '/api/households/$householdId/health';

  /// A saúde de quem a pessoa vê: a sua e, para os adultos, a das crianças e a de quem a partilhou.
  Future<List<PersonHealth>> getHealth(String householdId) async => [
    for (final p in await _send('GET', '${_health(householdId)}/') as List)
      PersonHealth.fromJson(p as Map<String, dynamic>),
  ];

  Future<void> saveHealthCard(String householdId, String userId, HealthCard card, {bool sharedWithAdults = false}) =>
      _send(
        'PUT',
        '${_health(householdId)}/$userId/card',
        body: {'card': card.toJson(), 'sharedWithAdults': sharedWithAdults},
      );

  /// Cria (com [id]) ou muda um medicamento de [userId].
  Future<void> saveMedication(
    String householdId,
    String userId, {
    required String id,
    required bool isNew,
    required String name,
    String? dose,
    required List<String> times,
    DateTime? startDate,
    DateTime? endDate,
    String? notes,
  }) {
    final body = {
      'id': id,
      'name': name,
      'dose': dose,
      'times': times,
      'startDate': startDate == null ? null : apiDate(startDate),
      'endDate': endDate == null ? null : apiDate(endDate),
      'notes': notes,
    };
    return isNew
        ? _send('POST', '${_health(householdId)}/$userId/medications', body: body)
        : _send('PUT', '${_health(householdId)}/medications/$id', body: body);
  }

  Future<void> deleteMedication(String householdId, String id) =>
      _send('DELETE', '${_health(householdId)}/medications/$id');

  /// "Já tomou": marca ou desmarca uma toma.
  Future<void> markDose(String householdId, DoseInfo dose, {required bool taken}) =>
      _send(taken ? 'PUT' : 'DELETE', '${_health(householdId)}/medications/${dose.path}');

  /// "Cheguei bem": avisa a casa (com o [id] escolhido na app, repetir não avisa duas vezes).
  Future<void> checkIn(String householdId, {required String id, required CheckInPlace place, String? label}) =>
      _send('POST', '/api/households/$householdId/check-ins', body: {'id': id, 'place': place.wire, 'label': ?label});

  /// Pede a alguém da casa que avise quando chegar.
  Future<void> askToCheckIn(String householdId, String userId, {String? where}) =>
      _send('POST', '/api/households/$householdId/check-ins/ask', body: {'userId': userId, 'where': ?where});

  /// Uma página do mural; com [before], as mensagens anteriores a esse instante.
  Future<WallPage> getWall(String householdId, {DateTime? before}) async {
    final query = before == null ? '' : '?before=${Uri.encodeQueryComponent(before.toUtc().toIso8601String())}';
    return WallPage.fromJson(await _send('GET', '/api/households/$householdId/wall/$query') as Map<String, dynamic>);
  }

  /// Uma página do álbum da família; [skip] são as que já se têm.
  Future<MemoryPage> getMemories(String householdId, {int skip = 0}) async => MemoryPage.fromJson(
    await _send('GET', '/api/households/$householdId/memories${skip == 0 ? '' : '?skip=$skip'}')
        as Map<String, dynamic>,
  );

  /// Põe uma mensagem no mural (com o [id] escolhido na app: repetir não a duplica). Com [happenedOn], é uma memória
  /// antiga: vai para o álbum e não para o mural.
  Future<WallPost> postToWall(
    String householdId, {
    required String id,
    String? text,
    bool pinned = false,
    ({Uint8List bytes, String name})? photo,
    DateTime? happenedOn,
  }) async => WallPost.fromJson(
    await _send(
      'POST',
      '/api/households/$householdId/wall',
      upload: (
        field: 'photo',
        bytes: photo?.bytes,
        filename: photo?.name ?? 'foto.jpg',
        fields: {
          'id': id,
          'text': ?text,
          if (pinned) 'pinned': 'true',
          if (happenedOn != null) 'happenedOn': apiDate(happenedOn),
        },
      ),
    ) as Map<String, dynamic>,
  );

  Future<void> pinWallPost(String householdId, String postId, {required bool pinned}) =>
      _send('PUT', '/api/households/$householdId/wall/$postId/pin', body: {'pinned': pinned});

  /// A minha reação a uma mensagem; null tira-a.
  Future<void> reactToWallPost(String householdId, String postId, String? emoji) =>
      _send('PUT', '/api/households/$householdId/wall/$postId/reaction', body: {'emoji': emoji});

  Future<void> deleteWallPost(String householdId, String postId) =>
      _send('DELETE', '/api/households/$householdId/wall/$postId');

  Future<Uint8List> getWallPhoto(String householdId, String postId) async =>
      (await _execute('GET', '/api/households/$householdId/wall/$postId/photo')).bodyBytes;

  /// Envia a foto de prova de uma tarefa e devolve o id com que se conclui.
  Future<String> uploadChorePhoto(String householdId, Uint8List bytes, String name) async {
    final json = await _send(
      'POST',
      '/api/households/$householdId/chores/photos',
      upload: (field: 'photo', bytes: bytes, filename: name, fields: const {}),
    ) as Map<String, dynamic>;
    return json['id'] as String;
  }

  Future<Uint8List> getChorePhoto(String householdId, String photoId) async =>
      (await _execute('GET', '/api/households/$householdId/chores/photos/$photoId')).bodyBytes;

  /// O que se fez nas tarefas da casa; com [choreId], só nessa tarefa.
  Future<List<ChoreHistoryItem>> getChoreHistory(String householdId, {int days = 30, String? choreId}) async => [
    for (final i in await _send(
      'GET',
      '/api/households/$householdId/chores/history?days=$days${choreId == null ? '' : '&choreId=$choreId'}',
    ) as List)
      ChoreHistoryItem.fromJson(i as Map<String, dynamic>),
  ];

  /// Não aceita uma tarefa feita: os pontos deixam de contar e a tarefa volta para quem a fez. Com [force], aceita
  /// que a pessoa fique a dever pontos já trocados.
  Future<ChoreHistoryItem> rejectChoreCompletion(String householdId, String completionId, {bool force = false}) async =>
      ChoreHistoryItem.fromJson(
        await _send(
          'POST',
          '/api/households/$householdId/chores/completions/$completionId/reject${force ? '?force=true' : ''}',
        ),
      );

  /// Marca ou desmarca um passo de uma rotina. Se era o último, a rotina fica concluída ([completed]) e dá pontos.
  Future<({Chore chore, bool completed, int points})> setChoreStep(
    String householdId,
    String choreId,
    int index, {
    required bool done,
  }) async {
    final json = await _send(
      'POST',
      '/api/households/$householdId/chores/$choreId/steps/$index',
      body: {'done': done},
    ) as Map<String, dynamic>;
    return (
      chore: Chore.fromJson(json['chore'] as Map<String, dynamic>),
      completed: json['completed'] as bool,
      points: json['pointsEarned'] as int,
    );
  }

  Future<List<MemberChoreStats>> getChoreStats(String householdId, {int days = 30}) async {
    final json = await _send('GET', '/api/households/$householdId/chores/stats?days=$days') as Map<String, dynamic>;
    return (json['members'] as List).map((m) => MemberChoreStats.fromJson(m as Map<String, dynamic>)).toList();
  }

  // --- Histórico ---

  Future<List<ActivityItem>> getActivity(String householdId) async => [
    for (final a in await _send('GET', '/api/households/$householdId/activity') as List)
      ActivityItem.fromJson(a as Map<String, dynamic>),
  ];

  /// Desfaz uma alteração (o que foi criado sai, o que mudou ou foi apagado volta ao que era). Com [force], quem
  /// gere a área aceita que alguém fique a dever pontos já trocados.
  Future<void> undoActivity(String householdId, int entryId, {bool force = false}) =>
      _send('POST', '/api/households/$householdId/activity/$entryId/undo${force ? '?force=true' : ''}');

  // --- Mesada ---

  Future<List<Allowance>> getAllowances(String householdId) async => [
    for (final a in await _send('GET', '/api/households/$householdId/allowances') as List)
      Allowance.fromJson(a as Map<String, dynamic>),
  ];

  Future<Allowance> saveAllowance(
    String householdId,
    String userId, {
    required int amountCents,
    int bonusPerChoreCents = 0,
    AllowancePeriod period = AllowancePeriod.weekly,
  }) async => Allowance.fromJson(
    await _send(
      'PUT',
      '/api/households/$householdId/allowances/$userId',
      body: {'amountCents': amountCents, 'bonusPerChoreCents': bonusPerChoreCents, 'period': period.apiValue},
    ),
  );

  Future<void> stopAllowance(String householdId, String userId) =>
      _send('DELETE', '/api/households/$householdId/allowances/$userId');

  /// Marca o período que começa em [periodStart] como pago (com o valor que tem agora).
  Future<Allowance> payAllowance(String householdId, String userId, DateTime periodStart) async => Allowance.fromJson(
    await _send(
      'POST',
      '/api/households/$householdId/allowances/$userId/payments',
      body: {'periodStart': apiDate(periodStart)},
    ),
  );

  Future<void> undoAllowancePayment(String householdId, String userId, String paymentId) =>
      _send('DELETE', '/api/households/$householdId/allowances/$userId/payments/$paymentId');

  // --- Calendário ---

  /// Eventos, ocorrências e feriados entre dois dias (inclusive; no máximo 92 dias).
  Future<CalendarRange> getCalendar(String householdId, DateTime from, DateTime to) async {
    final query = 'from=${apiDate(from)}&to=${apiDate(to)}';
    final json = await _send('GET', '${_eventsPath(householdId)}?$query') as Map<String, dynamic>;
    return CalendarRange.fromJson(json);
  }

  Future<CalendarEvent> createEvent(String householdId, CalendarEventDraft draft, {String? id}) async =>
      CalendarEvent.fromJson(await _send('POST', _eventsPath(householdId), body: {...draft.toJson(), 'id': ?id}));

  Future<CalendarEvent> updateEvent(String householdId, String eventId, CalendarEventDraft draft) async =>
      CalendarEvent.fromJson(await _send('PUT', '${_eventsPath(householdId)}/$eventId', body: draft.toJson()));

  /// O meu lembrete num evento: null volta ao do evento, e uma lista vazia é não ser lembrado.
  Future<void> setMyReminder(String householdId, String eventId, List<int>? minutes) =>
      _send('PUT', '${_eventsPath(householdId)}/$eventId/my-reminder', body: {'minutes': minutes});

  /// Até 5 horas em que [people] estão livres, entre [from] e [to] (inclusive) e entre as horas do dia indicadas.
  Future<List<FreeSlot>> findFreeSlots(
    String householdId, {
    required Iterable<String> people,
    required int minutes,
    required DateTime from,
    required DateTime to,
    required int firstHour,
    required int lastHour,
  }) async {
    String hour(int h) => '${h.toString().padLeft(2, '0')}:00:00';
    final json = await _send(
      'POST',
      '${_eventsPath(householdId)}/free-slots',
      body: {
        'userIds': [...people],
        'durationMinutes': minutes,
        'from': apiDate(from),
        'to': apiDate(to),
        'earliest': hour(firstHour),
        'latest': hour(lastHour),
      },
    );
    return [for (final s in json as List) FreeSlot.fromJson(s as Map<String, dynamic>)];
  }

  Future<void> deleteEvent(String householdId, String eventId) =>
      _send('DELETE', '/api/households/$householdId/events/$eventId');

  /// Altera só a ocorrência de [date] de uma série ou, com [following], essa e as seguintes.
  Future<CalendarEvent> updateOccurrence(
    String householdId,
    String eventId,
    DateTime date,
    CalendarEventDraft draft, {
    bool following = false,
  }) async => CalendarEvent.fromJson(
    await _send('PUT', _occurrencePath(householdId, eventId, date, following), body: draft.toJson()),
  );

  /// Apaga só a ocorrência de [date] de uma série ou, com [following], essa e as seguintes.
  Future<void> deleteOccurrence(String householdId, String eventId, DateTime date, {bool following = false}) =>
      _send('DELETE', _occurrencePath(householdId, eventId, date, following));

  /// O endereço pessoal para subscrever o calendário da casa (é criado no primeiro pedido).
  Future<CalendarFeed> getCalendarFeed(String householdId) async =>
      CalendarFeed.fromJson(await _send('POST', '/api/households/$householdId/calendar-feed'));

  /// Se o endereço leva também os eventos que são só meus.
  Future<void> setCalendarFeedIncludesPrivate(String householdId, bool includes) =>
      _send('PUT', '/api/households/$householdId/calendar-feed', body: {'includesPrivate': includes});

  /// Desativa o endereço atual e devolve um novo.
  Future<CalendarFeed> renewCalendarFeed(String householdId) async {
    await _send('DELETE', '/api/households/$householdId/calendar-feed');
    return getCalendarFeed(householdId);
  }

  // --- Google Calendar, Outlook e iCloud ---

  Future<CalendarSyncOverview> getCalendarSync(String householdId) async => CalendarSyncOverview.fromJson(
    await _send('GET', '/api/households/$householdId/calendar-sync') as Map<String, dynamic>,
  );

  /// A página onde a pessoa autoriza o Kubico na sua conta (abre-se no navegador).
  /// [importVisibility] é quem vê o que lá se criar; sem ele (voltar a ligar), fica como estava.
  Future<Uri> authorizeCalendarSync(
    String householdId,
    CalendarProvider provider, {
    EventVisibility? importVisibility,
  }) async {
    final query = importVisibility == null ? '' : '?importVisibility=${importVisibility.apiValue}';
    final json = await _send('POST', '/api/households/$householdId/calendar-sync/${provider.name}/authorize$query');
    return Uri.parse((json as Map<String, dynamic>)['url'] as String);
  }

  Future<CalendarConnection> syncCalendarConnection(String householdId, String connectionId) async =>
      CalendarConnection.fromJson(
        await _send('POST', '/api/households/$householdId/calendar-sync/$connectionId/sync') as Map<String, dynamic>,
      );

  Future<void> setCalendarImport(String householdId, String connectionId, EventVisibility visibility) => _send(
    'PUT',
    '/api/households/$householdId/calendar-sync/$connectionId',
    body: {'importVisibility': visibility.apiValue},
  );

  /// Liga o iCloud com o Apple ID e uma palavra-passe específica da app (a Apple não tem página de autorização).
  Future<CalendarConnection> connectApple(
    String householdId,
    String appleId,
    String appPassword, {
    EventVisibility? importVisibility,
  }) async => CalendarConnection.fromJson(
    await _send(
      'POST',
      '/api/households/$householdId/calendar-sync/apple',
      body: {'appleId': appleId, 'appPassword': appPassword, 'importVisibility': ?importVisibility?.apiValue},
    ) as Map<String, dynamic>,
  );

  /// Desliga a conta: o calendário do Kubico é apagado lá; os eventos ficam no Kubico.
  Future<void> disconnectCalendar(String householdId, String connectionId) =>
      _send('DELETE', '/api/households/$householdId/calendar-sync/$connectionId');

  // --- Recompensas ---

  /// Aprovar sozinho os pedidos até [autoApproveUpTo] pontos (null: todos esperam por um adulto).
  Future<void> saveRewardSettings(String householdId, {int? autoApproveUpTo}) =>
      _send('PUT', '/api/households/$householdId/rewards/settings', body: {'autoApproveUpTo': autoApproveUpTo});

  Future<RewardsOverview> getRewards(String householdId) async =>
      RewardsOverview.fromJson(await _send('GET', '/api/households/$householdId/rewards') as Map<String, dynamic>);

  Future<Reward> createReward(String householdId, RewardDraft draft) async =>
      Reward.fromJson(await _send('POST', '/api/households/$householdId/rewards', body: draft.toJson()));

  Future<Reward> updateReward(String householdId, String rewardId, RewardDraft draft) async =>
      Reward.fromJson(await _send('PUT', '/api/households/$householdId/rewards/$rewardId', body: draft.toJson()));

  Future<void> deleteReward(String householdId, String rewardId) =>
      _send('DELETE', '/api/households/$householdId/rewards/$rewardId');

  /// Pede a recompensa: fica à espera de um adulto, ou aprovada logo se quem pede for adulto.
  Future<RewardRedemption> redeemReward(String householdId, String rewardId) async => RewardRedemption.fromJson(
    await _send('POST', '/api/households/$householdId/rewards/$rewardId/redeem') as Map<String, dynamic>,
  );

  Future<RewardRedemption> decideRedemption(String householdId, String redemptionId, {required bool approve}) async {
    final action = approve ? 'approve' : 'reject';
    final json = await _send('POST', '/api/households/$householdId/redemptions/$redemptionId/$action');
    return RewardRedemption.fromJson(json as Map<String, dynamic>);
  }

  /// Cancela um pedido que ainda está à espera; os pontos voltam.
  Future<void> cancelRedemption(String householdId, String redemptionId) =>
      _send('DELETE', '/api/households/$householdId/redemptions/$redemptionId');

  // --- Avisos ---

  /// Os avisos mais recentes (de todas as casas) e quantos estão por ler.
  Future<(List<AppNotification>, int)> getNotifications() async {
    final json = await _send('GET', '/api/notifications') as Map<String, dynamic>;
    final items = json['items'] as List;
    return ([for (final n in items) AppNotification.fromJson(n as Map<String, dynamic>)], json['unreadCount'] as int);
  }

  /// Marca como lidos os avisos indicados ou, sem [ids], todos.
  Future<void> markNotificationsRead([List<String>? ids]) =>
      _send('POST', '/api/notifications/read', body: {'ids': ?ids});

  Future<NotificationPreferences> getNotificationPreferences() async =>
      NotificationPreferences.fromJson(await _send('GET', '/api/notifications/preferences') as Map<String, dynamic>);

  Future<NotificationPreferences> saveNotificationPreferences(NotificationPreferences preferences) async =>
      NotificationPreferences.fromJson(
        await _send('PUT', '/api/notifications/preferences', body: preferences.toJson()) as Map<String, dynamic>,
      );

  /// Manda já para o email da pessoa um exemplo do resumo semanal.
  Future<void> sendWeeklyEmailExample() => _send('POST', '/api/notifications/weekly-email/example');

  /// O token push deste telemóvel (do Firebase), para receber os avisos fora da app.
  Future<void> registerPushDevice(String token, String platform) =>
      _send('POST', '/api/notifications/devices', body: {'token': token, 'platform': platform});

  Future<void> unregisterPushDevice(String token) =>
      _send('POST', '/api/notifications/devices/unregister', body: {'token': token});

  String _occurrencePath(String householdId, String eventId, DateTime date, bool following) =>
      '${_eventsPath(householdId)}/$eventId/occurrences/${apiDate(date)}?scope=${following ? 'following' : 'this'}';

  String _eventsPath(String householdId) => '/api/households/$householdId/events';

  String _itemsPath(String householdId, String listId) => '/api/households/$householdId/lists/$listId/items';

  // --- HTTP ---

  /// Pedido com resposta em JSON (ou vazia). [upload] envia um ficheiro (multipart) em vez de [body].
  Future<dynamic> _send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    _Upload? upload,
    Duration? timeout,
    String? timeoutMessage,
  }) async {
    final cache = this.cache;
    final cacheable = cache != null && method == 'GET' && ResponseCache.isCacheable(path);
    try {
      final response = await _execute(
        method,
        path,
        body: body,
        upload: upload,
        limit: timeout,
        timeoutMessage: timeoutMessage,
      );
      showingCopy.value = false;
      if (cacheable) cache.write(path, utf8.decode(response.bodyBytes));
      return _decode(response.bodyBytes);
    } on ApiException catch (e) {
      // Sem ligação: a última cópia desta leitura, se houver (o ecrã abre com ela e avisa que é uma cópia).
      final copy = e.statusCode == 0 && cacheable ? cache.read(path) : null;
      if (copy == null) rethrow;
      showingCopy.value = true;
      return _decode(utf8.encode(copy));
    }
  }

  /// Faz o pedido com a sessão; num 401 renova a sessão e repete uma vez. Erros viram [ApiException].
  Future<http.Response> _execute(
    String method,
    String path, {
    Map<String, dynamic>? body,
    _Upload? upload,
    Duration? limit,
    String? timeoutMessage,
    bool retry = true,
  }) async {
    final uri = Uri.parse('$baseUrl$path');
    final http.BaseRequest request;
    if (upload != null) {
      final multipart = http.MultipartRequest(method, uri)..fields.addAll(upload.fields);
      if (upload.bytes case final bytes?) {
        multipart.files.add(http.MultipartFile.fromBytes(upload.field, bytes, filename: upload.filename));
      }
      request = multipart;
    } else {
      final plain = http.Request(method, uri);
      if (body != null) {
        plain.headers['Content-Type'] = 'application/json';
        plain.body = jsonEncode(body);
      }
      request = plain;
    }
    request.headers['Accept'] = 'application/json';
    request.headers['Accept-Language'] = AppLanguage.acceptLanguage;
    if (accessToken != null) request.headers['Authorization'] = 'Bearer $accessToken';
    if (deviceKind != null) request.headers['X-Kubico-Device'] = deviceKind!;

    final http.Response response;
    try {
      final wait = limit ?? (upload == null ? timeout : uploadTimeout);
      response = await http.Response.fromStream(await _http.send(request).timeout(wait)).timeout(wait);
    } on TimeoutException {
      throw timeoutMessage == null
          ? ApiException(0, 'Sem ligação ao servidor. Verifica a tua internet.'.tr)
          : ApiException(408, timeoutMessage);
    } on Exception {
      throw ApiException(0, 'Sem ligação ao servidor. Verifica a tua internet.'.tr);
    }
    if (response.statusCode >= 200 && response.statusCode < 300) return response;

    final renew = onUnauthorized;
    if (response.statusCode == 401 && retry && accessToken != null && renew != null && !_authPaths.contains(path)) {
      if (await renew()) {
        return _execute(
          method,
          path,
          body: body,
          upload: upload,
          limit: limit,
          timeoutMessage: timeoutMessage,
          retry: false,
        );
      }
    }

    final problem = _decode(response.bodyBytes);
    throw ApiException(
      response.statusCode,
      _errorMessage(response.statusCode, problem),
      code: problem is Map<String, dynamic> && problem['code'] is String ? problem['code'] as String : null,
    );
  }

  /// Lê uma lista e deixa de fora o que não se consegue ler (um valor estragado, ou de uma versão nova da API), em
  /// vez de falhar o ecrã todo.
  static List<T> _readable<T>(Object? json, T Function(Map<String, dynamic> json) read) {
    final result = <T>[];
    for (final item in json as List) {
      try {
        result.add(read(item as Map<String, dynamic>));
      } catch (e) {
        debugPrint('Kubico: registo que não se consegue ler ($e)');
      }
    }
    return result;
  }

  static dynamic _decode(List<int> bytes) {
    if (bytes.isEmpty) return null;
    try {
      return jsonDecode(utf8.decode(bytes));
    } on FormatException {
      return null; // Corpo que não é JSON (ex.: página de erro de um proxy).
    }
  }

  static const _genericTitles = {
    'One or more validation errors occurred.',
    'Bad Request',
    'Unauthorized',
    'Forbidden',
    'Not Found',
    'Conflict',
    'An error occurred while processing your request.',
  };

  static String _errorMessage(int status, dynamic body) {
    if (body is Map<String, dynamic>) {
      // Erros de validação: mostra a primeira mensagem.
      final errors = body['errors'];
      if (errors is Map && errors.isNotEmpty) {
        final first = errors.values.first;
        if (first is List && first.isNotEmpty) return first.first.toString();
      }
      // O título é a mensagem do servidor, em português; os títulos genéricos do ASP.NET (em inglês) não servem.
      final title = body['title'];
      if (title is String && title.isNotEmpty && !_genericTitles.contains(title)) return title;
    }
    return switch (status) {
      400 => 'Verifica os dados introduzidos.'.tr,
      401 => 'A tua sessão expirou. Entra novamente.'.tr,
      403 => 'Não tens permissão para fazer isto.'.tr,
      404 => 'Não encontrado.'.tr,
      _ => 'Ocorreu um erro inesperado ($status).'.tr,
    };
  }
}
