import 'package:flutter/material.dart';

import '../../../../core/design/app_card.dart';
import '../../../../core/design/app_dialog.dart';
import '../../../../core/theme/app_tokens.dart';
import '../../../../core/widgets/app_toast.dart';
import '../../../business/data/business_repository.dart';
import '../../../business/models/business.dart';
import '../../data/service_cloud.dart';
import '../../models/phase_messages.dart';
import '../../models/service_models.dart';
import 'screens_card.dart';
import 'split_view.dart';

/// Servicios › Mensajes por fase: el texto de WhatsApp de cada fase (Recibido, En
/// proceso, Listo, Entregado). Se ve como le llega al cliente; «Editar» abre el texto. Cada
/// fase se apaga y queda guardado de una (0.18.31).
class MessagesView extends StatefulWidget {
  final Business business;
  final ServiceTemplate template;

  const MessagesView({super.key, required this.business, required this.template});

  @override
  State<MessagesView> createState() => _MessagesViewState();
}

class _MessagesViewState extends State<MessagesView> {
  late PhaseMessages _messages = PhaseMessages.of(widget.business.serviceMessages, widget.template);

  /// Los guardados van en fila: dos toques seguidos no se pisan
  Future<void> _queue = Future.value();

  /// Un trabajo de ejemplo para la vista previa
  WorkOrder get _sample {
    final now = DateTime.now();
    final t = widget.template;
    final example = t.examples.isEmpty ? 'Servicio' : t.examples.first.name;
    return WorkOrder(
      id: 'muestra',
      businessId: widget.business.id,
      number: '3',
      plate: t.identifier == IdentifierKind.plate ? 'ABC12D' : (t.identifier == IdentifierKind.serial ? 'SN4821' : null),
      vehicleKind: t.usesVehicleKinds ? t.vehicleKinds.first.code : null,
      customerName: 'Carlos Pérez',
      lines: [WorkOrderLine(serviceId: 'x', name: example, price: 15000, staffIds: const ['juan'])],
      createdAt: now,
      updatedAt: now,
    );
  }

  String _preview(String text) => PhaseMessages.render(
        text,
        order: _sample,
        template: widget.template,
        businessName: widget.business.name,
        staffNames: const {'juan': 'Juan'},
        turn: 3,
        waitMinutes: 25,
      );

  bool get _forCustomers => ServiceCloud.availableFor(widget.business);

  Future<void> _set(MessagePhase phase, PhaseMessage message, {String? done}) {
    final before = _messages.phases[phase]!;
    return _save(_messages.copyWith(phase, message), () => _messages.copyWith(phase, before), done: done);
  }

  Future<void> _setLink(bool on) => _save(_messages.withLink(on), () => _messages.withLink(!on));

  Future<void> _save(PhaseMessages next, PhaseMessages Function() undo, {String? done}) {
    setState(() => _messages = next);
    return _queue = _queue.then((_) async {
      try {
        await BusinessRepository.instance.updateBusiness(id: widget.business.id, serviceMessages: _messages.encode());
        if (mounted && done != null) AppToast.showSuccess(context, done);
      } catch (e) {
        if (!mounted) return;
        // No quedó guardado: vuelve a como estaba
        setState(() => _messages = undo());
        AppToast.showError(context, 'No se pudo guardar: $e');
      }
    });
  }

  Future<void> _edit(MessagePhase phase) async {
    final current = _messages.phases[phase]!;
    final text = await AppSidePanel.show<String>(
      context: context,
      title: 'Mensaje «${phase.label}»',
      subtitle: phase.when,
      builder: (_) => _MessageEditor(
        initial: current.text,
        original: PhaseMessages.defaults(widget.template).phases[phase]!.text,
        withId: widget.template.usesIdentifier,
        preview: _preview,
      ),
    );
    if (text == null || text == current.text || !mounted) return;
    await _set(phase, PhaseMessage(enabled: _messages.phases[phase]!.enabled, text: text), done: 'Mensaje guardado');
  }

  @override
  Widget build(BuildContext context) => SplitView(
        onRefresh: () async {},
        builder: (context, wide) {
          final cards = [
            for (final p in MessagePhase.values) _card(p),
            if (_forCustomers) ScreensCard(business: widget.business),
          ];
          return [
            Text('La app los deja escritos y tú los envías por WhatsApp. Apaga los que no uses.',
                style: AppText.body(context, color: context.colors.inkMuted)),
            const SizedBox(height: AppSpace.lg),
            if (!wide)
              for (final card in cards) Padding(padding: const EdgeInsets.only(bottom: AppSpace.md), child: card)
            else
              for (var i = 0; i < cards.length; i += 2)
                Padding(
                  padding: const EdgeInsets.only(bottom: AppSpace.lg),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(child: cards[i]),
                      const SizedBox(width: AppSpace.lg),
                      Expanded(child: i + 1 < cards.length ? cards[i + 1] : const SizedBox()),
                    ],
                  ),
                ),
          ];
        },
      );

  Widget _card(MessagePhase phase) {
    final m = _messages.phases[phase]!;
    final withLink = phase == MessagePhase.received && _forCustomers;
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(phase.label, style: AppText.title(context)),
                    Text(phase.when, style: AppText.small(context)),
                  ],
                ),
              ),
              Semantics(
                label: 'Mensaje ${phase.label}',
                child: Switch(value: m.enabled, onChanged: (v) => _set(phase, PhaseMessage(enabled: v, text: m.text))),
              ),
            ],
          ),
          if (m.enabled) ...[
            const SizedBox(height: AppSpace.md),
            _Bubble(withLink && _messages.link
                ? PhaseMessages.addLink(_preview(m.text), 'stockealo.online/v/…')
                : _preview(m.text)),
            if (withLink)
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text('Enlace para ver cómo va', style: AppText.body(context)),
                subtitle: Text('Cada cliente ve solo su vehículo. Se vence al entregarlo.', style: AppText.small(context)),
                value: _messages.link,
                onChanged: _setLink,
              ),
            const SizedBox(height: AppSpace.sm),
            Align(
              alignment: Alignment.centerLeft,
              child: OutlinedButton(onPressed: () => _edit(phase), child: const Text('Editar')),
            ),
          ],
        ],
      ),
    );
  }
}

/// El mensaje como le llega al cliente
class _Bubble extends StatelessWidget {
  final String text;
  const _Bubble(this.text);

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.all(AppSpace.md),
        decoration: BoxDecoration(color: context.colors.successSoft, borderRadius: BorderRadius.circular(AppRadius.control)),
        child: Text(text, style: AppText.body(context)),
      );
}

/// Editar un mensaje: el texto, los datos que se llenan solos y cómo queda
class _MessageEditor extends StatefulWidget {
  final String initial;
  final String original;
  final bool withId;
  final String Function(String text) preview;

  const _MessageEditor({required this.initial, required this.original, required this.withId, required this.preview});

  @override
  State<_MessageEditor> createState() => _MessageEditorState();
}

class _MessageEditorState extends State<_MessageEditor> {
  late final _text = TextEditingController(text: widget.initial)..addListener(() => setState(() {}));

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _insert(String variable) {
    final at = _text.selection;
    final start = at.isValid ? at.start : _text.text.length;
    _text.value = TextEditingValue(
      text: _text.text.replaceRange(start, at.isValid ? at.end : start, variable),
      selection: TextSelection.collapsed(offset: start + variable.length),
    );
  }

  @override
  Widget build(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: _text,
            minLines: 4,
            maxLines: 8,
            maxLength: 500,
            textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(labelText: 'Texto'),
          ),
          Text('Toca para agregar un dato que se llena solo', style: AppText.small(context)),
          const SizedBox(height: AppSpace.sm),
          Wrap(
            spacing: AppSpace.xs,
            runSpacing: AppSpace.xs,
            children: [
              for (final v in PhaseMessages.variables.entries)
                if (v.key != '{placa}' || widget.withId)
                  ActionChip(label: Text(v.key), tooltip: v.value, onPressed: () => _insert(v.key)),
            ],
          ),
          const SizedBox(height: AppSpace.lg),
          Text('Así le llega al cliente', style: AppText.small(context)),
          const SizedBox(height: AppSpace.sm),
          _Bubble(widget.preview(_text.text)),
          if (_text.text != widget.original)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(onPressed: () => _text.text = widget.original, child: const Text('Volver al texto de Stockealo')),
            ),
          const SizedBox(height: AppSpace.lg),
          FilledButton(
            onPressed: _text.text.trim().isEmpty ? null : () => Navigator.pop(context, _text.text.trim()),
            child: const Text('Guardar'),
          ),
        ],
      );
}
