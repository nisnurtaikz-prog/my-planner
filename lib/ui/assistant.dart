import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../app_state.dart';
import '../core/assistant_tools.dart';
import '../services/chatgpt_auth.dart';
import '../services/assistant.dart';
import 'voice.dart';
import 'tokens.dart';
import '../core/i18n.dart';

/// AI-ассистент (wiki osnovnoe-ob-ai-assistante): чат, задачи меняет сразу, у каждого действия — «Отменить».
/// Модель — по подписке ChatGPT (вход) или по API-ключу. Без входа и ключа — «Требуется настройка» (FEATURE_MATRIX #66: никаких фиктивных ответов).
class AssistantScreen extends StatefulWidget {
  const AssistantScreen(this.app, {this.initial, this.heard = const [], this.autoSend = true, super.key});
  final AppState app;
  /// Сказанное голосом (удержание «＋») — отправляется сразу.
  final String? initial;
  /// Варианты распознавания [initial].
  final List<String> heard;
  /// false — сказанное только в поле ввода («Изменить» на экране записи).
  final bool autoSend;
  @override
  State<AssistantScreen> createState() => _AssistantScreenState();
}

class _Msg {
  _Msg(this.text, {this.mine = false, this.error = false, this.actions = const []});
  final String text;
  final bool mine, error;
  final List<AssistantAction> actions;
}

class _AssistantScreenState extends State<AssistantScreen> {
  late final _ai = Assistant(widget.app);
  final _msgs = <_Msg>[];
  final _input = TextEditingController();
  final _scroll = ScrollController();
  bool? _hasKey;
  bool _busy = false;
  bool _signingIn = false; // ждём подтверждения в браузере
  final _http = http.Client();

  @override
  void initState() {
    super.initState();
    _checkKey();
    if (widget.initial case final t?) {
      _input.text = t;
      if (widget.autoSend) WidgetsBinding.instance.addPostFrameCallback((_) => _send(widget.heard));
    }
  }

  Future<void> _checkKey() async {
    final k = await Assistant.readKey(_ai.provider);
    if (mounted) setState(() => _hasKey = k != null);
  }

  @override
  void dispose() {
    if (_signingIn) ChatGptAuth.cancel();
    _http.close();
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  /// [heard] — варианты распознавания: уходят модели, в чате не видны. Исправленное руками шлём без них.
  Future<void> _send([List<String> heard = const []]) async {
    final text = _input.text.trim();
    if (text.isEmpty || _busy) return;
    _input.clear();
    setState(() {
      _msgs.add(_Msg(text, mine: true));
      _busy = true;
    });
    _toEnd();
    try {
      final r = await _ai.send(voiceText(text, heard));
      _msgs.add(_Msg(r.text, actions: r.actions));
    } on AssistantError catch (e) {
      _msgs.add(_Msg(e.message, error: true));
    }
    if (!mounted) return;
    setState(() => _busy = false);
    _toEnd();
  }

  /// Микрофон: экран записи (Google, по-казахски), сказанное сразу уходит в этот чат.
  void _voice() => startVoice(context, widget.app, onText: (t, heard, send) {
        if (!mounted) return;
        _input.text = t;
        if (send) _send(heard);
      });

  void _toEnd() => WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_scroll.hasClients) _scroll.animateTo(0, duration: const Duration(milliseconds: 200), curve: Curves.easeOut);
      });

  Future<void> _undo(AssistantAction a) async {
    await _ai.undo(a);
    if (mounted) setState(() {});
  }

  Future<void> _useProvider(AiProvider p) async {
    if (p != _ai.provider) await widget.app.setSetting('aiProvider', p.name);
    _ai.reset();
    _msgs.clear();
  }

  void _snack(String text) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

  /// Вход в браузере; провайдер меняется только после удачного входа.
  Future<void> _signIn({bool other = false}) async {
    setState(() => _signingIn = true);
    try {
      await ChatGptAuth.signIn(_http, other: other);
      if (!mounted) return;
      await _useProvider(AiProvider.chatgpt);
      if (!mounted) return;
      await _checkKey();
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(tr('Подключена ваша подписка ChatGPT')),
          content: Text(tr('Запросы ассистента расходуют лимит вашего плана ChatGPT. Лимит для приложения можно изменить в настройках ChatGPT.')),
          actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr('Понятно')))],
        ),
      );
    } on AssistantError catch (e) {
      await _signInFailed(e.message);
    } catch (e) {
      await _signInFailed('$e');
    } finally {
      if (mounted) setState(() => _signingIn = false);
    }
  }

  /// Окном, а не плашкой: пользователь возвращается из браузера и за 4 секунды её не замечает.
  Future<void> _signInFailed(String why) async {
    debugPrint('Вход через ChatGPT: $why'); // причина без токенов — для разбора по logcat
    if (!mounted) return;
    setState(() => _signingIn = false);
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Не удалось войти')),
        content: SelectableText(why),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr('Понятно')))],
      ),
    );
  }

  Future<void> _manageUsage() async {
    try {
      await ChatGptAuth.browse(ChatGptAuth.usageUrl);
    } on AssistantError catch (e) {
      if (mounted) _snack(e.message);
    }
  }

  /// Провайдер и его ключ. Смена провайдера начинает новый чат: истории разных API несовместимы.
  /// Ключи — для тех, у кого нет подписки: спрятаны в «Дополнительно» ([keys] — сразу раскрыто).
  Future<void> _editKey({bool keys = false}) async {
    var p = _hasKey == true ? _ai.provider : AiProvider.chatgpt;
    if (keys && p == AiProvider.chatgpt) p = AiProvider.groq;
    var more = p != AiProvider.chatgpt;
    final signedIn = await Assistant.readKey(AiProvider.chatgpt) != null;
    if (!mounted) return;
    final c = TextEditingController();
    final r = await showDialog<(AiProvider, String?)>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, set) => AlertDialog(
          scrollable: true,
          title: Text(tr('Подключение ассистента')),
          content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            for (final x in more ? AiProvider.values : const [AiProvider.chatgpt])
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(x == p ? LucideIcons.circleCheck : LucideIcons.circle, color: x == p ? context.accent : null),
                title: Text(x.title),
                onTap: () => set(() => p = x),
              ),
            if (!more) TextButton(onPressed: () => set(() => more = true), child: Text(tr('Дополнительно: API-ключ'))),
            if (p != AiProvider.chatgpt) TextField(controller: c, obscureText: true, decoration: InputDecoration(hintText: tr('API-ключ (пусто — не менять)'))),
            const SizedBox(height: 12),
            Text(p == AiProvider.chatgpt ? tr('{0}\nСообщения и задачи, которые найдёт ассистент, отправляются OpenAI; задачи под паролем — никогда.', [tr(p.hint)]) : tr('{0}\nКлюч хранится только на телефоне. Сообщения и задачи, которые найдёт ассистент, '
                'отправляются провайдеру; задачи под паролем — никогда.', [tr(p.hint)]), style: Ty.caption.copyWith(color: ctx.pal.textSecondary)),
          ]),
          actions: [
            if (p != AiProvider.chatgpt || signedIn)
              TextButton(onPressed: () => Navigator.pop(ctx, (p, '')), child: Text(p == AiProvider.chatgpt ? tr('Выйти') : tr('Удалить ключ'))),
            TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr('Отмена'))),
            TextButton(onPressed: () => Navigator.pop(ctx, (p, c.text.trim().isEmpty ? null : c.text)), child: Text(p == AiProvider.chatgpt && !signedIn ? tr('Войти') : tr('Сохранить'))),
          ],
        ),
      ),
    );
    if (r == null) return;
    final (np, key) = r;
    if (np == AiProvider.chatgpt) {
      if (key == '') {
        if (!await ChatGptAuth.signOut(_http) && mounted) {
          _snack(tr('Вы вышли на телефоне, но ChatGPT это не подтвердил. Отключите приложение в настройках ChatGPT.'));
        }
        _ai.reset();
        return _checkKey();
      }
      if (!signedIn) return _signIn();
    } else if (key != null) {
      await Assistant.writeKey(np, key);
    }
    if (np != _ai.provider) await _useProvider(np);
    await _checkKey();
  }

  @override
  Widget build(BuildContext context) {
    final pal = context.pal;
    return Scaffold(
      appBar: AppBar(
        title: FittedBox(fit: BoxFit.scaleDown, child: Text(tr('AI-ассистент · {0}', [_ai.active.title.split(' ').first]))),
        actions: [
          IconButton(
            tooltip: tr('Новый чат'),
            icon: const Icon(LucideIcons.messageSquarePlus),
            onPressed: _busy
                ? null
                : () => setState(() {
                      _ai.reset();
                      _msgs.clear();
                    }),
          ),
          IconButton(tooltip: tr('Подключение ассистента'), icon: const Icon(LucideIcons.settings2), onPressed: _busy || _signingIn ? null : _editKey),
        ],
      ),
      body: switch (_hasKey) {
        _ when _signingIn => Center(
            child: Padding(
              padding: const EdgeInsets.all(32),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                const CircularProgressIndicator(),
                const SizedBox(height: 16),
                Text(tr('Подтвердите вход в браузере'), textAlign: TextAlign.center, style: Ty.body.copyWith(color: pal.text)),
                const SizedBox(height: 8),
                TextButton(onPressed: ChatGptAuth.cancel, child: Text(tr('Отмена'))),
              ]),
            ),
          ),
        null => const SizedBox(),
        false => Center(
            child: Padding(
              padding: const EdgeInsets.all(32),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Icon(LucideIcons.botMessageSquare, size: 48, color: pal.textSecondary),
                const SizedBox(height: 16),
                Text(tr('Требуется настройка'), style: Ty.title.copyWith(color: pal.text)),
                const SizedBox(height: 8),
                Text(tr('Войдите с подпиской ChatGPT (Go, Plus, Pro или Business) — ассистент будет создавать, искать и менять задачи по вашей просьбе.'),
                    textAlign: TextAlign.center, style: Ty.body.copyWith(color: pal.textSecondary)),
                const SizedBox(height: 16),
                FilledButton.icon(
                  style: FilledButton.styleFrom(backgroundColor: pal.text, foregroundColor: pal.bg),
                  onPressed: _signIn,
                  icon: Image.asset('assets/chatgpt-logo.png', width: 20, height: 20, color: pal.bg),
                  label: Text(tr('Войти через ChatGPT')),
                ),
                TextButton(onPressed: () => _signIn(other: true), child: Text(tr('Другой аккаунт ChatGPT'))),
                TextButton(onPressed: () => _editKey(keys: true), child: Text(tr('Дополнительно: API-ключ'))),
              ]),
            ),
          ),
        true => Column(children: [
            Expanded(
              child: _msgs.isEmpty
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(32),
                        child: Text(tr('Например: «Что у меня на завтра?», «Перенеси звонок маме на пятницу», '
                            '«Создай проект Ремонт и задачу купить краску»'),
                            textAlign: TextAlign.center, style: Ty.body.copyWith(color: pal.textSecondary)),
                      ),
                    )
                  : ListView.builder(
                      controller: _scroll,
                      reverse: true,
                      padding: const EdgeInsets.all(12),
                      itemCount: _msgs.length + (_busy ? 1 : 0),
                      itemBuilder: (_, i) {
                        if (_busy && i == 0) {
                          return const Align(
                            alignment: Alignment.centerLeft,
                            child: Padding(padding: EdgeInsets.all(12), child: SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2))),
                          );
                        }
                        return _bubble(context, _msgs[_msgs.length - 1 - (i - (_busy ? 1 : 0))]);
                      },
                    ),
            ),
            if (_ai.active == AiProvider.chatgpt)
              Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                Image.asset('assets/chatgpt-logo.png', width: 14, height: 14, color: pal.textSecondary),
                const SizedBox(width: 6),
                Text(tr('Используется подписка ChatGPT'), style: Ty.caption.copyWith(color: pal.textSecondary)),
                TextButton(onPressed: _manageUsage, child: Text(tr('Управлять'))),
              ]),
            SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 4, 4, 8),
                child: Row(children: [
                  Expanded(
                    child: TextField(
                      controller: _input,
                      minLines: 1,
                      maxLines: 5,
                      textInputAction: TextInputAction.send,
                      onSubmitted: (_) => _send(),
                      decoration: InputDecoration(hintText: tr('Сообщение')),
                    ),
                  ),
                  IconButton(
                    tooltip: tr('Голосовое сообщение'),
                    icon: Icon(LucideIcons.mic, color: context.accent),
                    onPressed: _busy ? null : _voice,
                  ),
                  IconButton(tooltip: tr('Отправить'), icon: Icon(LucideIcons.send, color: context.accent), onPressed: _busy ? null : _send),
                ]),
              ),
            ),
          ]),
      },
    );
  }

  Widget _bubble(BuildContext context, _Msg m) {
    final pal = context.pal;
    return Align(
      alignment: m.mine ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 4),
        padding: const EdgeInsets.all(12),
        constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * 0.85),
        decoration: BoxDecoration(
          color: m.mine ? context.accent.withValues(alpha: 0.2) : pal.surfaceHigh,
          borderRadius: BorderRadius.circular(Sz.cardR),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          for (final a in m.actions)
            Row(children: [
              Icon(a.undone ? LucideIcons.undo2 : LucideIcons.check, size: Sz.iconSmall, color: pal.textSecondary),
              const SizedBox(width: 8),
              Expanded(
                child: Text(a.label,
                    style: Ty.caption.copyWith(
                        color: pal.textSecondary, decoration: a.undone ? TextDecoration.lineThrough : null)),
              ),
              if (!a.undone) TextButton(onPressed: () => _undo(a), child: Text(tr('Отменить'))),
            ]),
          if (m.text.isNotEmpty)
            SelectableText(m.text, style: Ty.body.copyWith(color: m.error ? Colors.redAccent : pal.text)),
        ]),
      ),
    );
  }
}
