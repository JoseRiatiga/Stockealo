import 'dart:async';

import 'package:flutter/foundation.dart' show setEquals;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';

import '../../../../core/design/app_card.dart';
import '../../../../core/design/choice_box.dart';
import '../../../../core/theme/app_tokens.dart';
import '../../../../core/utils/currency_formatter.dart';
import '../../../../core/widgets/app_toast.dart';
import '../../../business/models/business.dart';
import '../../../home/navigation/app_pane.dart';
import '../../../products/data/product_image_service.dart';
import '../../data/service_board.dart';
import '../../data/services_repository.dart';
import '../../models/order_extra.dart';
import '../../models/service_models.dart';
import 'service_form.dart';

/// Con qué se cierra Recibir: el trabajo recién recibido ([created]) o uno que ya estaba
/// en Hoy y se quiso ver
typedef ReceiveResult = ({WorkOrder order, bool created});

/// Recibir un trabajo: placa o serial (si la plantilla lo usa), tipo de vehículo (que
/// define los precios), servicios en botones y cliente. Queda en espera con su turno.
///
/// 0.18.31: los datos del cliente salen solo con la placa completa e idéntica; si la
/// placa cambia se quita lo que puso la app y se respeta lo que escribió la persona.
class ReceiveForm extends StatefulWidget {
  final Business business;
  final ServiceTemplate template;

  /// Al lado de la lista (computador) en vez de pantalla completa
  final bool embedded;

  /// null = se cerró sin recibir
  final ValueChanged<ReceiveResult?> onDone;

  const ReceiveForm({super.key, required this.business, required this.template, this.embedded = false, required this.onDone});

  static Future<ReceiveResult?> open(BuildContext context, {required Business business, required ServiceTemplate template}) =>
      AppPane.open<ReceiveResult>(
        context,
        (ctx) => ReceiveForm(business: business, template: template, onDone: (r) => Navigator.pop(ctx, r)),
      );

  @override
  State<ReceiveForm> createState() => ReceiveFormState();
}

class ReceiveFormState extends State<ReceiveForm> {
  final _repo = ServicesRepository.instance;
  final _id = TextEditingController();
  final _name = TextEditingController();
  final _phone = TextEditingController();
  final _notes = TextEditingController();
  List<ShopService> _services = const [];
  Set<String> _selected = {};
  String? _kind;
  Timer? _debounce;
  bool _saving = false;

  /// El turno y la espera de quien llegue ahora
  ServiceBoard? _board;

  /// Las visitas de esa placa o ese cliente, la más reciente primero
  List<WorkOrder> _visits = const [];

  /// Esa placa ya tiene un trabajo sin entregar: se avisa, no se bloquea
  WorkOrder? _open;

  /// Lo que puso la app (no la persona), para quitarlo si la placa cambia
  String? _filledName;
  String? _filledPhone;
  String? _filledKind;
  Set<String>? _filledServices;

  // 0.14.0: taller, servicio técnico y lavandería
  final _kg = <String, TextEditingController>{};
  DateTime? _due;
  bool _needsQuote = false;
  final _accessories = TextEditingController();
  final _warranty = TextEditingController();
  final List<String> _photos = [];
  bool _uploading = false;
  late final String _photoKey = 'orden-${DateTime.now().millisecondsSinceEpoch}';

  double _kgOf(String serviceId) => double.tryParse((_kg[serviceId]?.text ?? '').trim().replaceAll(',', '.')) ?? 0;

  TextEditingController _kgField(String serviceId) => _kg.putIfAbsent(serviceId, TextEditingController.new);

  Future<void> _pickDue() async {
    final now = DateTime.now();
    final d = await showDatePicker(
      context: context,
      initialDate: _due ?? now.add(const Duration(days: 1)),
      firstDate: now.subtract(const Duration(days: 1)),
      lastDate: now.add(const Duration(days: 365)),
      helpText: '¿Cuándo se entrega?',
    );
    if (d != null) setState(() => _due = DateTime(d.year, d.month, d.day, 17));
  }

  /// Foto al recibir: queda en la nube con la orden
  Future<void> _addPhoto(ImageSource source) async {
    final file = await ImagePicker().pickImage(source: source, maxWidth: 1600, imageQuality: 80);
    if (file == null || !mounted) return;
    setState(() => _uploading = true);
    try {
      final url = await ProductImageService.instance.uploadBytes(
        businessId: widget.business.id,
        productId: '$_photoKey-${_photos.length + 1}',
        bytes: await file.readAsBytes(),
        mimeType: file.mimeType,
      );
      if (mounted) setState(() => _photos.add(url));
    } catch (e) {
      if (mounted) AppToast.showWarning(context, 'No se pudo subir la foto: $e');
    } finally {
      if (mounted) setState(() => _uploading = false);
    }
  }

  ServiceTemplate get _t => widget.template;

  @override
  void initState() {
    super.initState();
    _repo.servicesHere(widget.business.id).then((list) {
      if (mounted) setState(() => _services = list);
    });
    _repo.loadBoard(widget.business.id).then((board) {
      if (mounted) setState(() => _board = board);
    });
  }

  @override
  void dispose() {
    _debounce?.cancel();
    for (final c in [_id, _name, _phone, _notes, _accessories, _warranty, ..._kg.values]) {
      c.dispose();
    }
    super.dispose();
  }

  /// Ya hay algo escrito o elegido: no se cierra sin preguntar
  bool get hasContent =>
      _selected.isNotEmpty || _photos.isNotEmpty || [_id, _name, _phone, _notes, _accessories].any((c) => c.text.trim().isNotEmpty);

  void _changed() {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 250), _lookup);
  }

  /// Lo que identifica al cliente ahora mismo; sirve para descartar una búsqueda vieja
  String get _key => _t.usesIdentifier
      ? WorkOrder.normalizePlate(_id.text)
      : [
          if (_phone.text != _filledPhone) ServicesRepository.samePhone(_phone.text) else '',
          if (_name.text != _filledName) ServicesRepository.sameName(_name.text) else '',
        ].join('|');

  Future<void> _lookup() async {
    _debounce?.cancel();
    _debounce = null;
    final key = _key;
    final biz = widget.business.id;
    var visits = const <WorkOrder>[];
    if (_t.usesIdentifier) {
      if (key.isNotEmpty) visits = await _repo.exactVisits(biz, plate: key);
    } else {
      // Primero el teléfono, que es de una sola persona; si no, el nombre completo
      final [phone, name] = key.split('|');
      if (phone.length >= 7) visits = await _repo.exactVisits(biz, phone: phone);
      if (visits.isEmpty && name.length >= 3) visits = await _repo.exactVisits(biz, name: name);
    }
    if (!mounted || key != _key) return;
    setState(() {
      _clearFilled();
      _open = _t.usesIdentifier ? visits.where((o) => o.isOpen && _isHere(o)).firstOrNull : null;
      _visits = [for (final o in visits) if (o.status == WorkOrder.delivered) o];
      _fill(visits);
    });
  }

  bool _isHere(WorkOrder o) => _board == null || _board!.orders.any((x) => x.id == o.id);

  /// Quita lo que había puesto la app; lo que la persona escribió o cambió se queda
  void _clearFilled() {
    if (_filledName != null && _name.text == _filledName) _name.clear();
    if (_filledPhone != null && _phone.text == _filledPhone) _phone.clear();
    if (_filledKind != null && _kind == _filledKind) _kind = null;
    if (_filledServices != null && setEquals(_selected, _filledServices)) _selected = {};
    _filledName = _filledPhone = _filledKind = null;
    _filledServices = null;
  }

  void _fill(List<WorkOrder> visits) {
    String? latest(String? Function(WorkOrder) of) =>
        visits.map(of).where((v) => (v ?? '').trim().isNotEmpty).firstOrNull;
    final name = latest((o) => o.customerName);
    if (name != null && _name.text.trim().isEmpty) _name.text = _filledName = name;
    // Dos clientes pueden llamarse igual: por el nombre solo se pone un teléfono si es uno
    final phones = {for (final o in visits) ServicesRepository.samePhone(o.customerPhone ?? '')}..remove('');
    final phone = latest((o) => o.customerPhone);
    if (phone != null && _phone.text.trim().isEmpty && (_t.usesIdentifier || phones.length == 1)) {
      _phone.text = _filledPhone = phone;
    }
    final kind = latest((o) => o.vehicleKind);
    if (_t.kindsRequired && _kind == null && _t.vehicleKinds.any((k) => k.code == kind)) _kind = _filledKind = kind;
  }

  /// Los servicios de la última visita que todavía se ofrecen
  Set<String> get _sameAsLast {
    final last = _visits.firstOrNull;
    if (last == null) return const {};
    final ids = {for (final l in last.lines) l.serviceId};
    final kind = _t.usesVehicleKinds ? last.vehicleKind : null;
    return {
      for (final s in _services)
        if (ids.contains(s.id) && (!_t.kindsRequired || s.offeredFor(kind))) s.id,
    };
  }

  void _repeatLast() => setState(() {
        final same = _sameAsLast;
        final kind = _visits.first.vehicleKind;
        if (_t.usesVehicleKinds && _kind != kind) _kind = _filledKind = kind;
        _selected = {...same};
        _filledServices = same;
      });

  List<ShopService> get _offered => [
        for (final s in _services)
          if (!_t.kindsRequired || s.offeredFor(_kind)) s,
      ];

  double _price(ShopService s) => ServicesRepository.linePrice(s, _t.usesVehicleKinds ? _kind : null);

  /// Lo de la línea: en la lavandería, precio por kilo × kilos
  double _lineTotal(ShopService s) => _t.byWeight ? _price(s) * _kgOf(s.id) : _price(s);

  double get _total => _offered.where((s) => _selected.contains(s.id)).fold(0.0, (sum, s) => sum + _lineTotal(s));

  Future<void> _save() async {
    // Tocó «Recibir» apenas terminó de escribir: primero se mira esa placa
    if (_debounce != null) {
      final warned = _open?.id;
      await _lookup();
      if (!mounted) return;
      if (_open != null && _open!.id != warned) {
        AppToast.showWarning(context, '${_open!.title} ya está en Hoy. Si es otro trabajo, toca «Recibir» otra vez.');
        return;
      }
    }
    if (_t.kindsRequired && _kind == null) {
      AppToast.showWarning(context, 'Elige el tipo de vehículo: de eso dependen los precios.');
      return;
    }
    final chosen = _offered.where((s) => _selected.contains(s.id)).toList();
    if (chosen.isEmpty) {
      AppToast.showWarning(context, 'Elige al menos un servicio.');
      return;
    }
    if (_t.byWeight && chosen.any((s) => _kgOf(s.id) <= 0)) {
      AppToast.showWarning(context, 'Escribe la cantidad (kilos o prendas) de cada servicio.');
      return;
    }
    setState(() => _saving = true);
    try {
      final order = await _repo.createOrder(
        businessId: widget.business.id,
        plate: _t.usesIdentifier ? _id.text : null,
        vehicleKind: _t.usesVehicleKinds ? _kind : null,
        customerName: _name.text,
        customerPhone: _phone.text,
        notes: _notes.text,
        lines: [
          for (final s in chosen)
            WorkOrderLine(
              serviceId: s.id,
              name: s.name,
              price: _lineTotal(s),
              commissionPct: s.commissionPct,
              quantity: _t.byWeight ? _kgOf(s.id) : 1,
              unit: _t.byWeight ? _t.unitFor(s.name) : null,
            ),
        ],
      );
      // Entrega, presupuesto, fotos, accesorios y garantía (0.14.0)
      final extra = OrderExtra(
        dueAt: _due,
        quoteStatus: _needsQuote ? OrderExtra.quotePending : null,
        stage: _needsQuote ? 'ESPERANDO_APROBACION' : null,
        accessories: _accessories.text.trim().isEmpty ? null : _accessories.text.trim(),
        photos: List.of(_photos),
        warrantyDays: int.tryParse(_warranty.text.trim()),
      );
      final saved = extra.isEmpty ? order : await _repo.setExtra(order, extra);
      if (mounted) widget.onDone((order: saved, created: true));
    } catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      AppToast.showError(context, 'No se pudo guardar: $e');
    }
  }

  /// «Turno 4, empieza en unos 35 min»
  String? get _turnText {
    final board = _board;
    if (board == null) return null;
    final wait = board.waitForNext();
    final turn = 'Turno ${board.nextTurn}';
    final free = board.staff.any((s) => s.isActive && board.isFree(s.id) && board.activeLineOf(s.id) == null);
    if (board.nextTurn == 1 && free) return '$turn, puede empezar ya';
    return wait == null ? turn : (wait == 0 ? '$turn, empieza pronto' : '$turn, empieza en unos $wait min');
  }

  Widget _idField(StockealoColors c) {
    final upper = TextInputFormatter.withFunction((_, v) => v.copyWith(text: v.text.toUpperCase()));
    if (_t.identifier != IdentifierKind.plate) {
      return TextField(
        controller: _id,
        autofocus: true,
        textCapitalization: TextCapitalization.characters,
        inputFormatters: [upper],
        onChanged: (_) => _changed(),
        decoration: InputDecoration(labelText: _t.identifierLabel),
      );
    }
    OutlineInputBorder border(double width) => OutlineInputBorder(
        borderRadius: BorderRadius.circular(AppRadius.control), borderSide: BorderSide(color: AppPalette.ink, width: width));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(_t.identifierLabel!, style: AppText.small(context, weight: FontWeight.w600, color: c.ink)),
        const SizedBox(height: AppSpace.sm),
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 280),
          child: Semantics(
            label: _t.identifierLabel,
            child: TextField(
              key: const ValueKey('receive-plate'),
              controller: _id,
              autofocus: true,
              textAlign: TextAlign.center,
              textCapitalization: TextCapitalization.characters,
              inputFormatters: [upper],
              onChanged: (_) => _changed(),
              cursorColor: AppPalette.ink,
              style: AppText.display(context, color: AppPalette.ink),
              decoration: InputDecoration(
                filled: true,
                fillColor: AppPalette.plate,
                hintText: 'ABC12D',
                hintStyle: AppText.display(context, color: AppPalette.ink.withValues(alpha: 0.3)),
                enabledBorder: border(2),
                focusedBorder: border(3),
              ),
            ),
          ),
        ),
      ],
    );
  }

  /// Ya hay un trabajo abierto con esa placa
  Widget _openNotice(StockealoColors c) => Padding(
        padding: const EdgeInsets.only(top: AppSpace.md),
        child: AppCard(
          color: c.warningSoft,
          child: _NoticeRow(
            title: _t.identifier == IdentifierKind.plate
                ? 'Esta placa ya está en Hoy'
                : 'Este ${_t.identifierLabel!.toLowerCase()} ya está en Hoy',
            detail: _open!.servicesText,
            action: OutlinedButton(
              onPressed: () => widget.onDone((order: _open!, created: false)),
              child: const Text('Ver ese trabajo'),
            ),
          ),
        ),
      );

  /// «Diego ya vino 4 veces»: quién es y lo mismo de la última vez
  Widget _visitsCard(StockealoColors c) {
    final last = _visits.first;
    final who = (last.customerName ?? '').trim().split(' ').first;
    final times = _visits.length == 1 ? 'una vez' : '${_visits.length} veces';
    return Padding(
      padding: const EdgeInsets.only(top: AppSpace.md),
      child: AppCard(
        color: c.successSoft,
        child: _NoticeRow(
          title: who.isEmpty ? 'Ya vino $times' : '$who ya vino $times',
          detail: 'Última: ${last.servicesText}',
          action: _sameAsLast.isEmpty ? null : OutlinedButton(onPressed: _repeatLast, child: const Text('Lo mismo')),
        ),
      ),
    );
  }

  List<Widget> _customerFields() => [
        TextField(
          controller: _name,
          autofocus: !_t.usesIdentifier,
          textCapitalization: TextCapitalization.words,
          onChanged: _t.usesIdentifier ? null : (_) => _changed(),
          decoration: InputDecoration(labelText: _t.usesIdentifier ? 'Nombre (opcional)' : 'Cliente'),
        ),
        const SizedBox(height: AppSpace.md),
        TextField(
          controller: _phone,
          keyboardType: TextInputType.phone,
          onChanged: _t.usesIdentifier ? null : (_) => _changed(),
          decoration: const InputDecoration(labelText: 'WhatsApp (opcional)', helperText: 'Para avisarle cuando esté listo'),
        ),
      ];

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final turn = _turnText;
    return ServiceForm(
      title: 'Recibir ${_t.unit.toLowerCase()}',
      embedded: widget.embedded,
      onClose: () => widget.onDone(null),
      footer: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(CurrencyFormatter.format(_total), style: AppText.amount(context, size: AppText.sizePage)),
                if (turn != null) Text(turn, style: AppText.small(context)),
              ],
            ),
          ),
          const SizedBox(width: AppSpace.md),
          FilledButton(onPressed: _saving ? null : _save, child: Text(_saving ? 'Guardando...' : 'Recibir')),
        ],
      ),
      children: [
        if (_t.usesIdentifier) _idField(c) else ..._customerFields(),
        if (_open != null) _openNotice(c),
        if (_visits.isNotEmpty) _visitsCard(c),
        if (_t.usesVehicleKinds) ...[
          FormLabel(_t.kindsAreVehicles ? _t.kindsTitle : '${_t.kindsTitle} (opcional)'),
          ChoiceBoxes<String>(
            neutral: true,
            columns: 3,
            options: [for (final k in _t.vehicleKinds) (value: k.code, label: k.label, detail: null)],
            value: _kind,
            // Sin vehículos (barbería) se puede quitar la variante tocándola otra vez
            onChanged: (code) => setState(() {
              _filledKind = null;
              _kind = !_t.kindsAreVehicles && _kind == code ? null : code;
              if (_kind == null) return;
              // Lo que no se ofrece para ese tipo se quita
              _selected.removeWhere((id) => !_services.any((s) => s.id == id && s.offeredFor(code)));
            }),
          ),
        ],
        const FormLabel('Servicios'),
        if (_t.kindsRequired && _kind == null)
          Text('Elige el tipo de vehículo para ver los servicios y sus precios.', style: AppText.body(context, color: c.inkMuted))
        else if (_offered.isEmpty)
          Text('No hay servicios activos. Agrégalos en Precios.', style: AppText.body(context, color: c.inkMuted))
        else
          LayoutBuilder(
            builder: (context, box) => EvenGrid(
              columns: box.maxWidth >= 520 ? 3 : 2,
              children: [
                for (final s in _offered)
                  ChoiceBox(
                    neutral: true,
                    label: s.name,
                    detail: '${CurrencyFormatter.format(_price(s))}'
                        '${_t.byWeight ? (_t.unitFor(s.name) == 'kg' ? ' el kilo' : ' la prenda') : ''}',
                    selected: _selected.contains(s.id),
                    onTap: () => setState(() => _selected.contains(s.id) ? _selected.remove(s.id) : _selected.add(s.id)),
                  ),
              ],
            ),
          ),
        // Lavandería: kilos de cada servicio elegido
        if (_t.byWeight)
          for (final s in _offered.where((s) => _selected.contains(s.id)))
            Padding(
              padding: const EdgeInsets.only(top: AppSpace.sm),
              child: TextField(
                controller: _kgField(s.id),
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(
                  labelText: '${_t.unitFor(s.name) == 'kg' ? 'Kilos' : 'Prendas'} de ${s.name}',
                  suffixText: _t.unitFor(s.name),
                  isDense: true,
                ),
              ),
            ),
        if (_t.usesDueDate) ...[
          const SizedBox(height: AppSpace.md),
          OutlinedButton.icon(
            onPressed: _pickDue,
            icon: const Icon(Icons.event_outlined, size: 18),
            label: Text(_due == null ? '¿Cuándo se entrega? (opcional)' : 'Entrega: ${_due!.day}/${_due!.month}/${_due!.year}'),
          ),
        ],
        if (_t.usesQuote)
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            value: _needsQuote,
            onChanged: (v) => setState(() => _needsQuote = v),
            title: const Text('El cliente debe aprobar el presupuesto'),
            subtitle: const Text('No se empieza hasta que lo apruebe (en el local o por WhatsApp)'),
          ),
        if (_t.usesReception) ...[
          const SizedBox(height: AppSpace.sm),
          TextField(
            controller: _accessories,
            textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(labelText: 'Accesorios que deja (opcional)', hintText: 'Cargador, estuche, llaves…'),
          ),
          const SizedBox(height: AppSpace.sm),
          TextField(
            controller: _warranty,
            keyboardType: TextInputType.number,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            decoration: const InputDecoration(labelText: 'Garantía (opcional)', suffixText: 'días'),
          ),
          const SizedBox(height: AppSpace.sm),
          Wrap(
            spacing: AppSpace.sm,
            runSpacing: AppSpace.sm,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              for (final url in _photos)
                ClipRRect(
                  borderRadius: BorderRadius.circular(AppRadius.control),
                  child: Image.network(url, width: 64, height: 64, fit: BoxFit.cover),
                ),
              OutlinedButton.icon(
                onPressed: _uploading ? null : () => _addPhoto(ImageSource.camera),
                icon: const Icon(Icons.photo_camera_outlined, size: 18),
                label: Text(_uploading ? 'Subiendo…' : 'Tomar foto'),
              ),
              TextButton(
                onPressed: _uploading ? null : () => _addPhoto(ImageSource.gallery),
                child: const Text('Elegir foto'),
              ),
            ],
          ),
        ],
        if (_t.usesIdentifier) ...[const SizedBox(height: AppSpace.lg), ..._customerFields()],
        const SizedBox(height: AppSpace.md),
        TextField(
          controller: _notes,
          textCapitalization: TextCapitalization.sentences,
          decoration: const InputDecoration(labelText: 'Nota (opcional)'),
        ),
      ],
    );
  }
}

/// Aviso corto con su botón al lado
class _NoticeRow extends StatelessWidget {
  final String title;
  final String detail;
  final Widget? action;

  const _NoticeRow({required this.title, required this.detail, this.action});

  @override
  Widget build(BuildContext context) => Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: AppText.body(context, weight: FontWeight.w700)),
                Text(detail, style: AppText.small(context, color: context.colors.ink)),
              ],
            ),
          ),
          if (action != null) ...[const SizedBox(width: AppSpace.sm), action!],
        ],
      );
}
