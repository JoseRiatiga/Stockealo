import 'package:flutter/material.dart';
import '../../../team/data/person_names.dart';
import '../../../../core/utils/clock_text.dart';
import '../../../../core/design/qty_stepper.dart';
import 'package:intl/intl.dart';

import '../../../../core/design/app_dialog.dart';
import '../../../home/navigation/app_pane.dart';
import '../../../../core/design/module_header.dart';
import '../../../../core/design/filter_tabs.dart';
import '../../../../core/design/stat_card.dart';
import '../../../../core/design/status_pill.dart';
import '../../../../core/services/data_events.dart';
import '../../../../core/theme/app_tokens.dart';
import '../../../../core/utils/money_input.dart';
import '../../../../core/utils/currency_formatter.dart';
import '../../../../core/widgets/app_toast.dart';
import '../../../business/data/branch_repository.dart';
import '../../../business/presentation/active_business_scope.dart';
import '../../../business/presentation/widgets/branch_picker_sheet.dart';
import '../../../pro/data/pro_service.dart';
import '../../../services/data/commissions_repository.dart';
import '../../../services/data/services_repository.dart';
import '../../../services/models/service_models.dart';
import '../../data/cash_register_repository.dart';
import '../../../sales/data/sales_repository.dart';
import '../../../sales/models/payment_method.dart';
import '../../../sales/presentation/widgets/digital_ticket_modal.dart';
import '../../models/cash_session.dart';
import '../widgets/open_cash.dart';
import '../../../sales/presentation/widgets/sale_document.dart';
import '../../../../core/permissions/permissions.dart';
import '../../../../core/permissions/permission_guard.dart';
import '../../../team/presentation/widgets/authorization_gate.dart';
import '../widgets/cash_move_auth.dart';
import '../../../dashboard/presentation/widgets/stocky_floating_button.dart';

/// Caja (lugar del menú): abrir el turno con una base, registrar entradas y
/// salidas, ver lo cobrado por forma de pago y cerrar contando el dinero (también
/// por billetes y monedas), con el resultado en grande («La caja está justa»).
/// Es el único cierre del día: con Pro Servicios suma lo de servicios.
class CashRegisterScreen extends StatefulWidget {
  final String businessId;
  final String userName;

  /// Dentro del marco de la app (lugar del menú): sin barra propia
  final bool embedded;

  /// Rol de quien usa la caja: sin «Ver lo esperado en caja» cuenta a ciegas (0.15.0)
  final String role;

  const CashRegisterScreen({
    super.key,
    required this.businessId,
    required this.userName,
    this.role = 'OWNER',
    this.embedded = false,
  });

  @override
  State<CashRegisterScreen> createState() => _CashRegisterScreenState();
}

/// El cierre de caja como tiquete: lo que entró y salió, lo esperado, lo contado
/// y el sello CAJA JUSTA, FALTAN o SOBRAN
SaleDocument cashTicket(CashSession s, CashSummary sum, [List<String> servicesLines = const []]) {
  final diff = s.difference ?? 0;
  const money = CurrencyFormatter.format;
  return SaleDocument(
    title: 'Cierre de caja',
    number: 'CAJA-${DateFormat('yyMMdd-HHmm').format(s.closedAt ?? DateTime.now())}',
    date: s.closedAt ?? DateTime.now(),
    lines: const [],
    total: s.countedAmount ?? 0,
    totalLabel: 'Contado',
    sellerName: PersonNames.display(s.closedBy ?? s.openedBy),
    before: [
      TicketRow('Abrió', '${PersonNames.display(s.openedBy)} · ${clockText(s.openedAt)}'),
      // Todo lo vendido junto (0.18.19): antes solo se veía cada medio por separado
      // La devolución se ve (0.18.21): antes el total bajaba sin decir por qué
      if (sum.returns >= 0.5) ...[
        TicketRow('Ventas', money(sum.soldGross)),
        TicketRow('Devoluciones', '-${money(sum.returns)}'),
      ],
      TicketRow('Total vendido', money(sum.soldTotal), bold: true),
      TicketRow('Base', money(sum.openingAmount)),
      for (final e in sum.byMethod.entries) TicketRow(CashRegisterRepository.methodLabel(e.key), money(e.value)),
      // Transferencias por banco (0.18.12)
      for (final e in sum.bankBreakdown) TicketRow('  ${e.key}', money(e.value)),
      if (sum.tipsIn > 0) TicketRow('Propinas en efectivo', money(sum.tipsIn)),
      for (final e in sum.tipsByMethod.entries) TicketRow(CashRegisterRepository.tipsLabel(e.key), money(e.value)),
      // Del domiciliario, no del negocio (0.18.22)
      for (final e in sum.deliveryFees.entries) TicketRow(CashRegisterRepository.deliveryFeesLabel(e.key), money(e.value)),
      if (sum.tipsOut > 0) TicketRow('Propinas entregadas', '-${money(sum.tipsOut)}'),
      if (sum.entries > 0) TicketRow('Entradas', money(sum.entries)),
      if (sum.exits > 0) TicketRow('Salidas', '-${money(sum.exits)}'),
      if (sum.cashPurchases > 0) TicketRow('Mercancía de contado', '-${money(sum.cashPurchases)}'),
      TicketRow('Esperado en efectivo', money(s.expectedAmount ?? sum.expected), bold: true),
    ],
    after: [
      TicketRow('Diferencia', diff.abs() < 1 ? 'Ninguna' : '${diff > 0 ? '+' : '-'}${money(diff.abs())}', bold: true),
      for (final l in servicesLines) TicketRow('', l),
    ],
    notes: s.notes,
    closing: 'Cierre del turno',
    branch: BranchRepository.instance.ticketBranch(s.branchId),
    stamp: diff.abs() < 1
        ? const TicketStamp('CAJA JUSTA', tone: AppTone.success)
        : TicketStamp(diff < 0 ? 'FALTAN' : 'SOBRAN', detail: money(diff.abs()), tone: diff < 0 ? AppTone.danger : AppTone.warning),
  );
}

/// Cierre en arqueo ciego (0.15.0): solo lo contado; lo esperado y la diferencia los ve el dueño
SaleDocument blindCashTicket(CashSession s) => SaleDocument(
      title: 'Cierre de caja',
      number: 'CAJA-${DateFormat('yyMMdd-HHmm').format(s.closedAt ?? DateTime.now())}',
      date: s.closedAt ?? DateTime.now(),
      lines: const [],
      total: s.countedAmount ?? 0,
      totalLabel: 'Contado',
      sellerName: PersonNames.display(s.closedBy ?? s.openedBy),
      before: [TicketRow('Abrió', '${PersonNames.display(s.openedBy)} · ${clockText(s.openedAt)}')],
      notes: s.notes,
      closing: 'Cierre del turno · arqueo ciego',
      branch: BranchRepository.instance.ticketBranch(s.branchId),
      stamp: const TicketStamp('ENTREGADA', tone: AppTone.info),
    );

/// Resultado de contar la caja: justa, faltan o sobran (con su tono)
({String text, AppTone tone}) cashResult(double diff) {
  if (diff.abs() < 1) return (text: 'La caja está justa', tone: AppTone.success);
  if (diff < 0) return (text: 'Faltan ${CurrencyFormatter.format(-diff)}', tone: AppTone.danger);
  return (text: 'Sobran ${CurrencyFormatter.format(diff)}', tone: AppTone.warning);
}

/// Diferencia del conteo contra lo esperado; null mientras no hay resultado que
/// mostrar: arqueo ciego, nada escrito o, contando por billetes, todavía en $0
/// (antes salía «Faltan» apenas se activaba el conteo)
double? countDiff({required double? counted, required double expected, required bool byDenomination, required bool blind}) {
  if (blind || counted == null) return null;
  if (byDenomination && counted <= 0) return null;
  return counted - expected;
}

/// Pestañas de la Caja (boceto 0.18.16): sin «Más», no hay nada más que poner
/// Filtro de Movimientos (0.18.20)
enum MovesFilter {
  all('Todo'),
  sales('Ventas'),
  moves('Entradas y salidas');

  final String label;
  const MovesFilter(this.label);
}

enum CashSection {
  shift('Turno'),
  moves('Movimientos'),
  closings('Cierres');

  final String label;

  const CashSection(this.label);
}

class _CashRegisterScreenState extends State<CashRegisterScreen> {
  CashSection _section = CashSection.shift;

  /// Arqueo ciego: cuenta la plata sin ver cuánto debería haber; el dueño ve la diferencia
  bool get _blind => !Permissions.can(widget.role, Perm.cashExpected);

  final _repo = CashRegisterRepository.instance;

  bool _loading = true;
  CashSession? _open;
  CashSummary? _summary;
  List<CashMovement> _movements = const [];

  /// Ventas, devoluciones y abonos del turno abierto (0.18.20)
  List<CashShiftSale> _shiftSales = const [];
  MovesFilter _movesFilter = MovesFilter.all;

  /// Filas de Movimientos a la vista: una caja semanal puede tener cientos
  static const _movesPage = 50;
  int _movesShown = _movesPage;
  List<CashSession> _history = const [];

  /// Con «Todas las sedes»: la caja abierta de cada sede y cuánto hay (0.18.14)
  List<({String name, CashSession session, CashSummary summary})> _allOpen = const [];

  @override
  void initState() {
    super.initState();
    _load();
    DataEvents.instance.salesVersion.addListener(_load);
    DataEvents.instance.cashVersion.addListener(_load);
    BranchRepository.instance.addListener(_load);
  }

  @override
  void dispose() {
    DataEvents.instance.salesVersion.removeListener(_load);
    DataEvents.instance.cashVersion.removeListener(_load);
    BranchRepository.instance.removeListener(_load);
    super.dispose();
  }

  Future<void> _load() async {
    await PersonNames.load(widget.businessId);
    final open = await _repo.getOpenSession(widget.businessId);
    final summary = open != null ? await _repo.summarize(open) : null;
    final moves = open != null ? await _repo.movements(open) : const <CashMovement>[];
    final shiftSales = open != null ? await _repo.shiftSales(open) : const <CashShiftSale>[];
    final history = await _repo.getClosedSessions(widget.businessId);
    final allOpen = <({String name, CashSession session, CashSummary summary})>[];
    if (BranchRepository.instance.viewAll.value) {
      for (final s in await _repo.openSessions(widget.businessId)) {
        allOpen.add((name: BranchRepository.instance.nameOf(s.branchId), session: s, summary: await _repo.summarize(s)));
      }
    }
    if (!mounted) return;
    setState(() {
      _allOpen = allOpen;
      _open = open;
      _summary = summary;
      _movements = moves;
      _shiftSales = shiftSales;
      _history = history;
      _loading = false;
    });
  }

  static double? _amount(String text) {
    final clean = text.replaceAll(RegExp(r'[^0-9]'), '');
    return clean.isEmpty ? null : MoneyInput.parse(clean);
  }

  String _hour(DateTime d) => clockText(d);

  /// Día y hora de una fila de Movimientos (0.18.20): «hoy 6:38 p. m.» o «30 nov ·
  /// 11:59 a. m.». Una caja semanal o que quedó abierta junta varios días
  String _when(DateTime d) => whenText(d);

  /// Entrada o salida. Sin [initial] (botón «Entrada o salida» del celular) se elige
  /// adentro si es entrada o salida
  Future<void> _movement([String? initial]) async {
    final session = _open;
    if (session == null) return;
    var kind = initial ?? CashMovement.exit;
    List<String> reasonsOf(String k) => k == CashMovement.exit ? CashMovement.exitReasons : CashMovement.entryReasons;
    var reason = reasonsOf(kind).first;
    final amount = TextEditingController();
    final note = TextEditingController();
    final ok = await AppSheet.show<bool>(
      context: context,
      title: initial == null
          ? 'Entrada o salida de dinero'
          : (kind == CashMovement.exit ? 'Sacar dinero de la caja' : 'Meter dinero a la caja'),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (initial == null) ...[
              SegmentedButton<String>(
                segments: const [
                  ButtonSegment(value: CashMovement.entry, label: Text('Entrada'), icon: Icon(Icons.add_outlined)),
                  ButtonSegment(value: CashMovement.exit, label: Text('Salida'), icon: Icon(Icons.remove_outlined)),
                ],
                selected: {kind},
                onSelectionChanged: (v) => setLocal(() {
                  kind = v.first;
                  reason = reasonsOf(kind).first;
                }),
              ),
              const SizedBox(height: AppSpace.md),
            ],
            Wrap(
              spacing: AppSpace.sm,
              runSpacing: AppSpace.sm,
              children: [
                for (final r in reasonsOf(kind))
                  ChoiceChip(
                    label: Text(CashMovement.reasons[r]!),
                    selected: reason == r,
                    showCheckmark: false,
                    onSelected: (_) => setLocal(() => reason = r),
                  ),
              ],
            ),
            const SizedBox(height: AppSpace.md),
            TextField(
              controller: amount,
              autofocus: true,
              keyboardType: TextInputType.number,
              inputFormatters: MoneyInput.formatters,
              decoration: const InputDecoration(labelText: 'Valor', prefixText: '\$ '),
            ),
            const SizedBox(height: AppSpace.sm),
            TextField(
              controller: note,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(labelText: 'Detalle (opcional)', hintText: 'Ej. almuerzo, bolsas, a Juan'),
            ),
            const SizedBox(height: AppSpace.lg),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Guardar')),
          ],
        ),
      ),
    );
    final value = _amount(amount.text);
    final detail = note.text;
    // The sheet is still animating out and its fields use the controllers: free them after
    Future<void>.delayed(const Duration(seconds: 1), () {
      amount.dispose();
      note.dispose();
    });
    if (ok != true || !mounted) return;
    // Antes de pedir autorización: sin valor, con ceros de más o más de lo que hay (0.16.4)
    final problem = await _repo.movementProblem(session: session, kind: kind, amount: value ?? 0);
    if (problem != null) {
      if (mounted) AppToast.showWarning(context, problem);
      return;
    }
    if (!mounted) return;
    // Sin permiso o una salida por encima del límite: pide autorización (0.15.0)
    final auth = await authorizeCashMove(context, businessId: widget.businessId, kind: kind, amount: value ?? 0);
    if (auth == null || !mounted) return;
    final authId = auth.isEmpty ? null : auth;
    try {
      await _repo.addMovement(
          session: session, kind: kind, reason: reason, amount: value ?? 0, note: detail, authRequestId: authId);
      await _load();
    } on StateError catch (e) {
      if (mounted) AppToast.showWarning(context, e.message);
    }
  }

  /// El negocio usa Servicios: tiene Pro Servicios y el módulo encendido. Con solo el
  /// plan, el tiquete decía «Servicios: 0 trabajos entregados» (0.18.18, el dueño)
  bool get _usesServices =>
      ProService.instance.status.value.services &&
      ((ActiveBusinessScope.of(context) ?? ActiveBusinessScope.read(context))?.servicesEnabled ?? false);

  /// Con Pro Servicios: lo atendido en el turno y lo que hizo cada persona
  Future<(List<String>, Map<String, dynamic>)> _servicesDay(CashSession session) async {
    if (!_usesServices) return (const <String>[], const <String, dynamic>{});
    final until = DateTime.now();
    // Solo lo de la sede de esta caja (Servicios por sede, 0.18.13)
    final orders = (await ServicesRepository.instance.searchHistory(session.businessId, '', limit: 500))
        .where((o) =>
            o.branchId == session.branchId &&
            o.status == WorkOrder.delivered &&
            !o.updatedAt.isBefore(session.openedAt) &&
            !o.updatedAt.isAfter(until))
        .toList();
    final earned = await CommissionsRepository.instance.earnedBetween(
        session.businessId, session.openedAt, until.add(const Duration(seconds: 1)),
        branch: (id: session.branchId));
    final staff = {
      for (final s in await ServicesRepository.instance.getStaff(session.businessId, includeInactive: true, where: StaffWhere.all))
        s.id: s.name
    };
    final extra = <String, dynamic>{
      'services_delivered': orders.length,
      'services_by_staff': {for (final e in earned) e.staffId: {'services': e.services, 'commissions': e.commissions, 'tips': e.tips}},
    };
    return (_servicesLines(extra, staff), extra);
  }

  /// Las líneas de servicios del tiquete, con lo que se guarda en el resumen del cierre
  static List<String> _servicesLines(Map<String, dynamic> extra, Map<String, String> staff) {
    final delivered = (extra['services_delivered'] as num?)?.toInt();
    if (delivered == null) return const [];
    final byStaff = extra['services_by_staff'];
    num n(Object? v) => v is num ? v : 0;
    return [
      'Servicios: $delivered ${delivered == 1 ? 'trabajo entregado' : 'trabajos entregados'}',
      if (byStaff is Map)
        for (final e in byStaff.entries)
          if (e.value is Map)
            () {
              final v = e.value as Map;
              final services = n(v['services']).toInt();
              final tips = n(v['tips']).toDouble();
              return '${staff[e.key] ?? 'Persona'}: $services ${services == 1 ? 'servicio' : 'servicios'} · '
                  'comisión ${CurrencyFormatter.format(n(v['commissions']).toDouble())}'
                  '${tips != 0 ? ' · propinas ${CurrencyFormatter.format(tips)}' : ''}';
            }(),
    ];
  }

  /// Un cierre anterior (0.18.16): su tiquete otra vez, para verlo, imprimirlo o compartirlo.
  /// El detalle se recalcula con lo del turno; los servicios salen de lo guardado al cerrar
  Future<void> _reopenTicket(CashSession closed) async {
    final CashSummary summary;
    var lines = const <String>[];
    try {
      summary = await _repo.summarize(closed);
      if (_usesServices && closed.summary['services_delivered'] != null) {
        final staff = {
          for (final s in await ServicesRepository.instance.getStaff(closed.businessId, includeInactive: true, where: StaffWhere.all))
            s.id: s.name
        };
        lines = _servicesLines(closed.summary, staff);
      }
    } catch (e) {
      if (mounted) AppToast.showError(context, 'No se pudo abrir el tiquete de ese cierre.');
      return;
    }
    if (!mounted) return;
    await _showTicket(closed, summary, lines);
  }

  Future<void> _close() async {
    final session = _open;
    final summary = _summary;
    if (session == null || summary == null) return;
    // Su propia caja, o la de otra persona si tiene «Cerrar la caja de otros»
    final mine = session.openedBy.trim().toLowerCase() == widget.userName.trim().toLowerCase();
    if (!PermissionGuard.check(context, mine ? Perm.cashOwn : Perm.cashOthers)) return;
    final (servicesLines, servicesExtra) = await _servicesDay(session);
    if (!mounted) return;
    // Arriba, el resumen del turno solo para mirar (0.18.16); en arqueo ciego, sin lo esperado
    final others = _otherMethodsCard(summary);
    final sold = _soldCard(summary);
    final header = <Widget>[
      if (sold != null) sold,
      if (!_blind) _cashCard(summary),
      if (others != null) others,
    ];
    Widget form() => _CloseForm(
          session: session,
          summary: summary,
          servicesLines: servicesLines,
          servicesExtra: servicesExtra,
          blind: _blind,
          header: header,
        );
    // Computador: panel a la derecha. Celular: página propia (antes, una hoja abajo)
    final closed = MediaQuery.sizeOf(context).width >= AppSidePanel.wideFrom
        ? await AppSidePanel.show<CashSession>(
            context: context,
            title: 'Cerrar caja',
            subtitle: 'Cuenta el efectivo que hay en la caja.',
            width: 520,
            builder: (_) => form(),
          )
        : await AppPane.push<CashSession>(
            context,
            MaterialPageRoute(
              builder: (_) => Scaffold(
                appBar: AppBar(title: const Text('Cerrar caja')),
                body: SafeArea(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.all(AppSpace.lg),
                    child: form(),
                  ),
                ),
              ),
            ),
          );
    if (closed == null || !mounted) return;
    await _load();
    if (!mounted) return;
    // El cierre sale como tiquete con el resultado en el sello
    final finalSummary = await _repo.summarize(closed);
    if (!mounted) return;
    await _showTicket(closed, finalSummary, servicesLines);
  }

  Future<void> _showTicket(CashSession closed, CashSummary finalSummary, List<String> servicesLines) async {
    final business = ActiveBusinessScope.read(context);
    final businessName = business?.name ?? 'Mi negocio';
    // Arqueo ciego: el tiquete dice lo contado, sin lo esperado ni la diferencia
    if (_blind) {
      await TicketViewer.show(
        context,
        business: business,
        businessName: businessName,
        doc: blindCashTicket(closed),
        headline: 'Caja cerrada',
        headlineTone: AppTone.info,
        subline: 'Contaste ${CurrencyFormatter.format(closed.countedAmount ?? 0)}',
        text: '$businessName\nCierre de caja\nContado: ${CurrencyFormatter.format(closed.countedAmount ?? 0)}'
            '${closed.closedBy != null ? '\nCerró: ${PersonNames.display(closed.closedBy)}' : ''}',
      );
      return;
    }
    final result = cashResult(closed.difference ?? 0);
    await TicketViewer.show(
      context,
      business: business,
      businessName: businessName,
      doc: cashTicket(closed, finalSummary, servicesLines),
      headline: 'Caja cerrada',
      headlineTone: result.tone,
      subline: result.text,
      text: CashRegisterRepository.receipt(
        businessName: businessName,
        session: closed,
        summary: finalSummary,
        servicesLines: servicesLines,
      ),
    );
  }

  /// «Barbería · Principal · Caja abierta · Jose»; la hora ya está en la barra de arriba
  String _line() {
    final branches = BranchRepository.instance;
    final open = _open;
    return [
      ((ActiveBusinessScope.of(context) ?? ActiveBusinessScope.read(context))?.name ?? 'Mi negocio'),
      if (branches.hasBranches) branches.viewAll.value ? 'Todas las sedes' : branches.nameOf(BranchRepository.active),
      if (!branches.viewAll.value && !_loading)
        open == null ? 'Caja cerrada' : 'Caja abierta · ${PersonNames.display(open.openedBy)}',
    ].join(' · ');
  }

  /// Botones principales (boceto 0.18.16). Con «Todas las sedes» no hay: solo se mira
  List<ModuleAction> _actions({required bool phone}) {
    if (_loading || BranchRepository.instance.viewAll.value) return const [];
    if (_open == null) {
      // En Turno el botón es el del formulario de abrir; en las otras, lleva allá
      if (_section == CashSection.shift) return const [];
      return [ModuleAction('Abrir caja', () => setState(() => _section = CashSection.shift), primary: true)];
    }
    final close = ModuleAction('Cerrar caja', _close, primary: true);
    // En el celular no caben tres al lado de Stocky: «Entrada o salida» pregunta adentro
    if (phone) return [ModuleAction('Entrada o salida', () => _movement()), close];
    return [
      ModuleAction('+ Entrada', () => _movement(CashMovement.entry)),
      ModuleAction('− Salida', () => _movement(CashMovement.exit)),
      close,
    ];
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final phone = ModuleBottomBar.isPhone(context);
    final actions = _actions(phone: phone);
    final body = Column(
      children: [
        ModuleHeader<CashSection>(
          line: _line(),
          tabs: [for (final s in CashSection.values) ModuleTab(s, s.label)],
          selected: _section,
          onSelect: (s) => setState(() => _section = s),
          actions: phone ? const [] : actions,
        ),
        Expanded(
          child: _loading
              ? const Center(child: CircularProgressIndicator())
              : RefreshIndicator(
                  onRefresh: _load,
                  child: ListView(
                    // Abajo, espacio para el botón de Stocky: no tapa los últimos montos (0.16.7)
                    padding: const EdgeInsets.fromLTRB(AppSpace.md + 2, AppSpace.sm, AppSpace.md + 2, StockyFloatingButton.clearance + AppSpace.lg),
                    children: [
                      Center(
                        child: ConstrainedBox(
                          // Turno usa dos columnas en el computador (boceto 0.18.16)
                          constraints: BoxConstraints(maxWidth: _section == CashSection.shift ? 1200 : 760),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: switch (_section) {
                              CashSection.shift => _shiftTab(),
                              CashSection.moves => _movesTab(),
                              CashSection.closings => _closingsTab(),
                            },
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
        ),
      ],
    );
    return Scaffold(
      backgroundColor: c.paper,
      appBar: widget.embedded ? null : AppBar(title: const Text('Caja')),
      bottomNavigationBar: phone && actions.isNotEmpty ? ModuleBottomBar(actions: actions) : null,
      body: body,
    );
  }

  /// Turno: la caja abierta con su cifra, o el formulario para abrirla
  List<Widget> _shiftTab() {
    // «Todas las sedes» solo mira (0.18.1): abrir, cerrar y mover es en una sede
    if (BranchRepository.instance.viewAll.value) {
      return [
        const AllBranchesNotice(text: 'Estás viendo todas las sedes. Para abrir, cerrar o mover la caja, elige una sede.'),
        const SizedBox(height: AppSpace.lg),
        _allOpenCard(),
      ];
    }
    if (_open != null) return [_openView()];
    return [
      Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _closedView(),
              if (_history.isNotEmpty) ...[const SizedBox(height: AppSpace.md), _lastClosingCard(_history.first)],
            ],
          ),
        ),
      ),
    ];
  }

  /// Movimientos: todo lo del turno abierto, lo más reciente arriba (0.18.20: antes
  /// solo las entradas y salidas; las ventas no se veían una por una)
  List<Widget> _movesTab() {
    final c = context.colors;
    Widget note(String text) => Padding(
          padding: const EdgeInsets.symmetric(vertical: AppSpace.lg),
          child: Text(text, textAlign: TextAlign.center, style: AppText.body(context, color: c.inkMuted)),
        );
    if (BranchRepository.instance.viewAll.value) {
      return const [AllBranchesNotice(text: 'Estás viendo todas las sedes. Para ver los movimientos de la caja, elige una sede.')];
    }
    if (_open == null) return [note('La caja está cerrada. Aquí sale todo lo del turno abierto: ventas, entradas y salidas.')];
    if (_movements.isEmpty && _shiftSales.isEmpty) {
      return [
        note('Todavía no hay ventas ni entradas o salidas en este turno.'),
        Wrap(
          alignment: WrapAlignment.center,
          spacing: AppSpace.md,
          children: [
            OutlinedButton(onPressed: () => _movement(CashMovement.entry), child: const Text('+ Entrada')),
            OutlinedButton(onPressed: () => _movement(CashMovement.exit), child: const Text('− Salida')),
          ],
        ),
      ];
    }
    return [_movesCard()];
  }

  /// Cierres: los turnos ya cerrados
  List<Widget> _closingsTab() {
    if (_history.isEmpty) {
      return [
        Padding(
          padding: const EdgeInsets.symmetric(vertical: AppSpace.lg),
          child: Text('Todavía no hay cierres de caja.',
              textAlign: TextAlign.center, style: AppText.body(context, color: context.colors.inkMuted)),
        ),
      ];
    }
    return [_historyCard()];
  }

  Widget _card({required List<Widget> children, EdgeInsets padding = const EdgeInsets.all(AppSpace.lg + 2)}) {
    final c = context.colors;
    return Container(
      padding: padding,
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(AppRadius.card),
        border: Border.all(color: c.line),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children),
    );
  }

  /// Cajas abiertas de todas las sedes (0.18.14): antes no se veía ninguna
  Widget _allOpenCard() {
    final c = context.colors;
    final canSee = !_blind;
    return _card(
        children: [
          Text('Cajas abiertas', style: AppText.title(context)),
          const SizedBox(height: AppSpace.sm),
          if (_allOpen.isEmpty)
            Text('Ninguna sede tiene la caja abierta.', style: AppText.small(context, color: c.inkMuted))
          else ...[
            for (final o in _allOpen)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: AppSpace.xs),
                child: Row(
                  children: [
                    Expanded(
                      child: Text('${o.name} · abierta desde las ${_hour(o.session.openedAt)}',
                          style: AppText.body(context)),
                    ),
                    Text(canSee ? CurrencyFormatter.format(o.summary.expected) : 'Abierta',
                        style: AppText.body(context, weight: FontWeight.w700)),
                  ],
                ),
              ),
            if (canSee && _allOpen.length > 1) ...[
              const Divider(),
              Row(
                children: [
                  Expanded(child: Text('Total en efectivo', style: AppText.body(context, weight: FontWeight.w700))),
                  Text(CurrencyFormatter.format(_allOpen.fold<double>(0, (t, o) => t + o.summary.expected)),
                      style: AppText.body(context, weight: FontWeight.w800)),
                ],
              ),
            ],
          ],
        ],
    );
  }

  Widget _closedView() {
    final t = ToneColors.of(context, AppTone.warning);
    return _card(
      children: [
        Row(
          children: [
            Container(
              width: 48,
              height: 48,
              decoration: BoxDecoration(color: t.soft, borderRadius: BorderRadius.circular(AppRadius.control + 2)),
              child: Icon(Icons.point_of_sale_outlined, color: t.strong),
            ),
            const SizedBox(width: AppSpace.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('La caja está cerrada', style: AppText.heading(context)),
                  Text('Ábrela con el efectivo con el que empiezas, para tener con qué dar vuelto.', style: AppText.small(context)),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: AppSpace.lg),
        OpenCashForm(
          businessId: widget.businessId,
          userName: widget.userName,
          onOpened: (_) {
            AppToast.showSuccess(context, 'Caja abierta');
            _load();
          },
        ),
        // Quien puede cambiar los módulos sabe dónde se apaga la Caja (0.18.18)
        if (Permissions.can(widget.role, Perm.modules)) ...[
          const SizedBox(height: AppSpace.md),
          Text('¿No usas la caja? Puedes apagarla en Ajustes › Módulos.', style: AppText.small(context)),
        ],
      ],
    );
  }

  /// Cómo quedó el último cierre, debajo del formulario de abrir; lleva a Cierres
  Widget _lastClosingCard(CashSession last) {
    final c = context.colors;
    final r = cashResult(last.difference ?? 0);
    return InkWell(
      borderRadius: BorderRadius.circular(AppRadius.card),
      onTap: () => setState(() => _section = CashSection.closings),
      child: _card(
        padding: const EdgeInsets.symmetric(horizontal: AppSpace.lg, vertical: AppSpace.md),
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Último cierre', style: AppText.small(context, color: c.inkMuted)),
                    Text(
                      '${toBeginningOfSentenceCase(DateFormat("EEEE d MMM", 'es_CO').format(last.closedAt!))} · '
                      'contado ${CurrencyFormatter.format(last.countedAmount ?? 0)}',
                      style: AppText.body(context, weight: FontWeight.w600),
                    ),
                  ],
                ),
              ),
              if (!_blind) StatusPill((last.difference ?? 0).abs() < 1 ? 'Justa' : r.text, tone: r.tone),
            ],
          ),
        ],
      ),
    );
  }

  /// Todo lo vendido en el turno, efectivo y transferencias juntos (0.18.19, pedido de
  /// una clienta). En arqueo ciego no: con él se sacaría el efectivo esperado
  Widget? _soldCard(CashSummary s) {
    if (_blind) return null;
    final c = context.colors;
    return _card(
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Vendiste en este turno', style: AppText.title(context)),
                  Text('Efectivo y transferencias juntos. Lo fiado no entra.', style: AppText.small(context, color: c.inkMuted)),
                ],
              ),
            ),
            const SizedBox(width: AppSpace.md),
            Text(CurrencyFormatter.format(s.soldTotal), style: AppText.amount(context, size: AppText.sizeTitle)),
          ],
        ),
        // La devolución se ve (0.18.21): «Ventas $70.000 · Devoluciones −$35.000»
        if (s.returns >= 0.5) ...[
          const SizedBox(height: AppSpace.sm),
          _row('Ventas', s.soldGross),
          _row('Devoluciones', -s.returns),
        ],
      ],
    );
  }

  /// Lo que hay que contar: el efectivo que debería haber, con su detalle y el total
  Widget _cashCard(CashSummary s) {
    final c = context.colors;
    final rows = <(String, double)>[
      ('Base inicial', s.openingAmount),
      ('Ventas en efectivo (${s.cashSalesCount})', s.cashSales + s.cashReturns),
      if (s.cashReturns != 0) ('Devoluciones en efectivo', -s.cashReturns),
      if (s.cashPayments != 0) ('Abonos de fiados en efectivo', s.cashPayments),
      if (s.tipsIn != 0) ('Propinas en efectivo', s.tipsIn),
      if (s.tipsOut != 0) ('Propinas entregadas', -s.tipsOut),
      if (s.entries != 0) ('Entradas', s.entries),
      if (s.exits != 0) ('Salidas', -s.exits),
      if (s.cashPurchases != 0) ('Mercancía de contado', -s.cashPurchases),
    ];
    return _card(
      children: [
        if (_blind) ...[
          // Arqueo ciego (0.15.0): sin lo esperado ni el detalle que lo deja calcular
          Text('Arqueo ciego', style: AppText.title(context)),
          const SizedBox(height: AppSpace.xs),
          Text('Al cerrar, cuentas el efectivo sin ver cuánto debería haber. El dueño ve si la caja cuadró.',
              style: AppText.small(context, color: c.inkMuted)),
        ] else ...[
          Text('Debería haber en efectivo', style: AppText.body(context, weight: FontWeight.w600, color: c.inkMuted)),
          Text(CurrencyFormatter.format(s.expected), style: AppText.figure(context)),
          // Que no se lea como el total de lo vendido (0.18.19)
          Text('Solo billetes y monedas. Las transferencias van aparte.', style: AppText.small(context, color: c.inkMuted)),
          if (s.tipsToDeliver > 0)
            Text('De eso, ${CurrencyFormatter.format(s.tipsToDeliver)} son propinas por entregar.',
                style: AppText.small(context, weight: FontWeight.w600, color: c.warning)),
          const SizedBox(height: AppSpace.md),
          for (final (label, value) in rows) _row(label, value),
          Divider(height: AppSpace.lg, color: c.line),
          _row('Total en efectivo', s.expected, bold: true),
        ],
      ],
    );
  }

  /// Lo cobrado por otros medios (sin el efectivo, que va arriba). El fiado va aparte:
  /// no es plata cobrada (antes salía «Fiado» como si lo fuera)
  Widget? _otherMethodsCard(CashSummary s) {
    final c = context.colors;
    const cashCodes = {PaymentMethod.cash, 'ABONO_EFECTIVO', PaymentMethod.credit};
    final others = [for (final e in s.byMethod.entries) if (!cashCodes.contains(e.key) && e.value.abs() >= 0.5) e];
    final credit = s.byMethod[PaymentMethod.credit] ?? 0;
    if (others.isEmpty && credit.abs() < 0.5 && s.tipsByMethod.isEmpty && s.deliveryFees.isEmpty) return null;
    return _card(
      children: [
        Text('Cobrado por otros medios', style: AppText.title(context)),
        const SizedBox(height: AppSpace.sm),
        if (others.isEmpty && s.tipsByMethod.isEmpty)
          Text('Nada todavía.', style: AppText.small(context, color: c.inkMuted))
        else
          for (final e in others) _row(CashRegisterRepository.methodLabel(e.key), e.value),
        // Propinas por Nequi o transferencia (0.18.21): para que el medio cuadre; no son venta
        for (final e in s.tipsByMethod.entries) _row(CashRegisterRepository.tipsLabel(e.key), e.value),
        // Domicilios que el cliente le pagó al negocio (0.18.22): para que el medio cuadre
        if (s.deliveryFees.isNotEmpty) ...[
          for (final e in s.deliveryFees.entries) _row(CashRegisterRepository.deliveryFeesLabel(e.key), e.value),
          Text('Son del domiciliario: no cuentan como venta ni en el efectivo esperado.', style: AppText.caption(context, color: c.inkMuted)),
        ],
        // Transferencias por banco (0.18.12)
        if (s.bankBreakdown.isNotEmpty) ...[
          const SizedBox(height: AppSpace.sm),
          Text('Transferencias por banco', style: AppText.small(context, weight: FontWeight.w600, color: c.inkMuted)),
          for (final e in s.bankBreakdown) _row('  ${e.key}', e.value),
        ],
        if (credit.abs() >= 0.5) ...[
          Divider(height: AppSpace.lg, color: c.line),
          Row(
            children: [
              Expanded(child: Text('Quedó fiado (no es plata cobrada)', style: AppText.body(context, color: c.inkMuted))),
              Text(CurrencyFormatter.format(credit), style: AppText.body(context, color: c.inkMuted)),
            ],
          ),
        ],
      ],
    );
  }

  /// Los últimos movimientos, en el computador al lado del efectivo
  Widget _lastMovesCard() {
    final last = _movements.reversed.take(5).toList();
    return _card(
      children: [
        Row(
          children: [
            Expanded(child: Text('Últimos movimientos', style: AppText.title(context))),
            TextButton(onPressed: () => setState(() => _section = CashSection.moves), child: const Text('Ver todos')),
          ],
        ),
        for (final m in last) _movementRow(m),
      ],
    );
  }

  /// Aviso de la caja abierta de otros días. Caja diaria: en rojo desde el día
  /// siguiente. Caja semanal (0.18.16): en gris mientras va la semana y en rojo
  /// desde el séptimo día
  Widget? _openNotice(CashSession session) {
    final closeDays = (ActiveBusinessScope.of(context) ?? ActiveBusinessScope.read(context))?.cashCloseDays ?? 1;
    // Mismo reloj con que se guarda la hora de apertura
    final now = DateTime.now();
    final since = DateFormat('d MMM', 'es_CO').format(session.openedAt);
    if (session.isStale(now, closeDays)) {
      return AttentionRow(
        icon: Icons.point_of_sale_outlined,
        tone: AppTone.danger,
        title: closeDays == 7
            ? 'La caja lleva ${session.daysOpen(now)} días abierta (desde el $since)'
            : 'La caja quedó abierta desde el $since',
        detail: closeDays == 7 ? 'Ciérrala para cuadrar la semana.' : 'Ciérrala para cuadrar ese día y abre la de hoy.',
        pill: 'Sin cerrar',
      );
    }
    if (closeDays == 7 && session.daysOpen(now) > 0) {
      return AttentionRow(
        icon: Icons.point_of_sale_outlined,
        tone: AppTone.neutral,
        title: 'Turno abierto desde el ${DateFormat("EEEE d MMM", 'es_CO').format(session.openedAt)}',
        detail: 'Tu caja se cierra cada semana.',
        pill: 'Semana',
      );
    }
    return null;
  }

  Widget _openView() {
    final session = _open!;
    final s = _summary!;
    final others = _otherMethodsCard(s);
    final sold = _soldCard(s);
    final stale = _openNotice(session);
    return LayoutBuilder(
      builder: (context, box) {
        final wide = box.maxWidth >= 860;
        final moves = _movements.isEmpty ? null : _lastMovesCard();
        final right = <Widget>[
          if (others != null) others,
          if (wide && moves != null) moves,
        ];
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (stale != null) ...[stale, const SizedBox(height: AppSpace.md)],
            if (sold != null) ...[sold, const SizedBox(height: AppSpace.md)],
            if (wide)
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(child: _cashCard(s)),
                  if (right.isNotEmpty) ...[
                    const SizedBox(width: AppSpace.md),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          for (var i = 0; i < right.length; i++) ...[
                            if (i > 0) const SizedBox(height: AppSpace.md),
                            right[i],
                          ],
                        ],
                      ),
                    ),
                  ],
                ],
              )
            else ...[
              _cashCard(s),
              if (others != null) ...[const SizedBox(height: AppSpace.md), others],
              if (_movements.isNotEmpty || _shiftSales.isNotEmpty)
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton(
                    onPressed: () => setState(() => _section = CashSection.moves),
                    child: const Text('Ver todo lo del turno'),
                  ),
                ),
            ],
          ],
        );
      },
    );
  }

  Widget _movesCard() {
    final c = context.colors;
    // Una sola lista por hora: ventas y abonos (ya vienen del más reciente) y entradas y salidas
    final rows = <({DateTime date, Widget row})>[
      if (_movesFilter != MovesFilter.moves)
        for (final s in _shiftSales) (date: s.date, row: _shiftSaleRow(s)),
      if (_movesFilter != MovesFilter.sales)
        for (final m in _movements) (date: m.date, row: _movementRow(m, withAuthor: true)),
    ]..sort((a, b) => b.date.compareTo(a.date));
    final shown = rows.take(_movesShown).toList();
    return _card(
      children: [
        Text('Movimientos del turno', style: AppText.title(context)),
        const SizedBox(height: AppSpace.sm),
        Align(
          alignment: Alignment.centerLeft,
          child: FilterTabs<MovesFilter>(
            options: {for (final f in MovesFilter.values) f: f.label},
            value: _movesFilter,
            onChanged: (f) => setState(() {
              _movesFilter = f;
              _movesShown = _movesPage;
            }),
          ),
        ),
        const SizedBox(height: AppSpace.sm),
        if (rows.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: AppSpace.md),
            child: Text(
              _movesFilter == MovesFilter.sales ? 'Todavía no hay ventas en este turno.' : 'Todavía no hay entradas ni salidas en este turno.',
              style: AppText.body(context, color: c.inkMuted),
            ),
          ),
        for (final r in shown) r.row,
        if (rows.length > shown.length)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              onPressed: () => setState(() => _movesShown += _movesPage),
              child: Text('Ver más (${rows.length - shown.length})'),
            ),
          ),
      ],
    );
  }

  /// Una venta, devolución o abono del turno (0.18.20). Con arqueo ciego sale sin el
  /// valor: sumándolas se sabría cuánto debería haber. Se anula desde Ventas, no aquí.
  Widget _shiftSaleRow(CashShiftSale s) {
    final c = context.colors;
    final kind = s.isPayment ? 'Abono de fiado' : (s.isReturn ? 'Devolución' : null);
    final what = [if (kind != null) kind, if (s.title.isNotEmpty) s.title].join(' · ');
    final seller = s.seller == null ? '' : PersonNames.display(s.seller);
    final detail = [s.methodLabel, if (seller.isNotEmpty) seller].join(' · ');
    // Al tocarla se ve su recibo (0.18.22). Con arqueo ciego no: el recibo trae el valor
    final canOpen = s.saleId != null && !_blind;
    return InkWell(
      borderRadius: BorderRadius.circular(AppRadius.control),
      onTap: canOpen ? () => _openReceipt(s) : null,
      child: Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('${_when(s.date)} · $what', style: AppText.body(context)),
                Text(detail, style: AppText.caption(context)),
              ],
            ),
          ),
          if (s.isCredit) ...[
            const StatusPill('Fiado', tone: AppTone.neutral, compact: true),
            const SizedBox(width: AppSpace.sm),
          ],
          if (!_blind)
            Text(
              CurrencyFormatter.format(s.total),
              style: AppText.amount(context,
                  size: AppText.sizeBody,
                  weight: FontWeight.w600,
                  color: s.isCredit ? c.inkMuted : (s.total < 0 ? c.danger : c.ink)),
            ),
        ],
      ),
      ),
    );
  }

  /// El recibo de una venta o devolución del turno
  Future<void> _openReceipt(CashShiftSale s) async {
    final sale = await SalesRepository.instance.getSaleById(s.saleId!);
    if (sale == null || !mounted) return;
    final lines = [
      for (final l in await SalesRepository.instance.linesOf(sale))
        if (l.isReturn == s.isReturn && !l.isVoided && (!s.isReturn || l.date == sale.date)) l,
    ];
    if (!mounted) return;
    await DigitalTicketModal.show(context, salesList: lines.isEmpty ? [sale] : lines);
  }

  /// Movimientos anulados y sus anulaciones (0.16.4)
  Set<String> get _voided => CashRegisterRepository.voidedIds(_movements);

  /// Una entrada o salida; se anula desde «⋮ › Anular» (0.18.16), ya no tocando la fila
  Widget _movementRow(CashMovement m, {bool withAuthor = false}) {
    final c = context.colors;
    final voided = _voided.contains(m.id);
    final original = m.voidsId == null ? null : _movements.where((o) => o.id == m.voidsId).firstOrNull;
    final label = m.voidsId != null
        ? '${_when(m.date)} · Anula ${original == null ? 'un movimiento' : '«${original.reasonLabel}» de las ${_hour(original.date)}'}'
        : '${_when(m.date)} · ${m.reasonLabel}${m.visibleNote == null ? '' : ' (${m.visibleNote})'}';
    final canVoid = _open != null && !voided && m.voidsId == null;
    // El nombre de quien la anotó, no su correo, como en Cierres (0.18.18)
    final author = withAuthor && m.createdBy != null ? PersonNames.display(m.createdBy) : null;
    return Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    label,
                    style: AppText.body(context, color: voided ? c.inkMuted : null)
                        .copyWith(decoration: voided && m.voidsId == null ? TextDecoration.lineThrough : null),
                  ),
                  if (author != null && author.isNotEmpty) Text(author, style: AppText.caption(context)),
                ],
              ),
            ),
            if (voided && m.voidsId == null) ...[
              const StatusPill('Anulado', tone: AppTone.neutral, compact: true),
              const SizedBox(width: AppSpace.sm),
            ],
            Text(
              CurrencyFormatter.format(m.signed),
              style: AppText.amount(context, size: AppText.sizeBody, weight: FontWeight.w600, color: voided ? c.inkMuted : (m.signed < 0 ? c.danger : c.ink))
                  .copyWith(decoration: voided && m.voidsId == null ? TextDecoration.lineThrough : null),
            ),
            if (canVoid)
              PopupMenuButton<String>(
                tooltip: 'Opciones del movimiento',
                icon: const Icon(Icons.more_vert, size: 20),
                onSelected: (_) => _voidMovement(m),
                itemBuilder: (_) => const [PopupMenuItem(value: 'void', child: Text('Anular'))],
              )
            else if (_open != null)
              const SizedBox(width: 40),
          ],
        ),
      );
  }

  /// Anula un movimiento equivocado: queda el contrario y los dos se ven tachados (0.16.4)
  Future<void> _voidMovement(CashMovement m) async {
    final session = _open;
    if (session == null) return;
    final problem = _repo.voidProblem(session, m, _movements);
    if (problem != null) {
      AppToast.showWarning(context, problem);
      return;
    }
    final ok = await AppDialog.confirm(
      context: context,
      title: 'Anular este movimiento',
      message: '${m.isExit ? 'Salida' : 'Entrada'} de ${CurrencyFormatter.format(m.amount)} '
          // La hora ya termina en «a. m.» o «p. m.»: sin otro punto (0.18.18)
          '(${m.reasonLabel.toLowerCase()}) de las ${_hour(m.date)} '
          '${m.isExit ? 'La plata vuelve a contar en la caja.' : 'La plata deja de contar en la caja.'} '
          'Queda anotado quién lo anuló.',
      confirmText: 'Anular',
      destructive: true,
      confirmIcon: Icons.block_outlined,
    );
    if (!ok || !mounted) return;
    String? authId;
    if (!Permissions.mine(Perm.cashMoves)) {
      authId = await AuthorizationGate.allow(
        context,
        businessId: widget.businessId,
        action: 'Anular un movimiento de caja de ${CurrencyFormatter.format(m.amount)}',
        reasons: const ['Tu rol no permite registrar entradas o salidas de dinero.'],
        amount: m.amount,
      );
      if (authId == null || !mounted) return;
    }
    try {
      await _repo.voidMovement(session: session, movement: m, authRequestId: authId);
      await _load();
      if (mounted) AppToast.showSuccess(context, 'Movimiento anulado');
    } on StateError catch (e) {
      if (mounted) AppToast.showWarning(context, e.message);
    }
  }

  Widget _row(String label, double amount, {bool bold = false}) {
    final c = context.colors;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          Expanded(child: Text(label, style: AppText.body(context, weight: bold ? FontWeight.w700 : FontWeight.w400))),
          Text(CurrencyFormatter.format(amount),
              style: AppText.amount(context, size: AppText.sizeBody, weight: bold ? FontWeight.w700 : FontWeight.w600, color: amount < 0 ? c.danger : c.ink)),
        ],
      ),
    );
  }

  Widget _historyCard() {
    return _card(
      children: [
        Text('Cierres anteriores', style: AppText.title(context)),
        Text('Toca un cierre para ver su tiquete.', style: AppText.caption(context)),
        const SizedBox(height: AppSpace.md),
        for (final s in _history) ...[
          InkWell(
            borderRadius: BorderRadius.circular(AppRadius.control),
            onTap: () => _reopenTicket(s),
            child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(toBeginningOfSentenceCase(DateFormat("EEEE d MMM, h:mm a", 'es_CO').format(s.closedAt!)),
                        style: AppText.body(context, weight: FontWeight.w600)),
                    Text(shiftText(s), style: AppText.small(context)),
                    Text(
                      '${_blind ? '' : 'Esperado ${CurrencyFormatter.format(s.expectedAmount ?? 0)} · '}Contado ${CurrencyFormatter.format(s.countedAmount ?? 0)}'
                      '${s.notes != null ? '\n${s.notes}' : ''}',
                      style: AppText.small(context),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: AppSpace.sm),
              if (!_blind)
                () {
                  final r = cashResult(s.difference ?? 0);
                  return StatusPill((s.difference ?? 0).abs() < 1 ? 'Justa' : r.text, tone: r.tone);
                }(),
              const SizedBox(width: AppSpace.xs),
              Icon(Icons.receipt_long_outlined, size: 18, color: context.colors.inkMuted),
            ],
          ),
          ),
          Divider(height: AppSpace.xl, color: context.colors.line),
        ],
      ],
    );
  }
}

/// Quién abrió y quién cerró (0.18.22), y a qué hora (0.18.25): «Abrió Juan 8:00 a. m. ·
/// Cerró Ana 8:05 p. m.». Si se abrió otro día, también dice cuál.
@visibleForTesting
String shiftText(CashSession s) {
  final closedAt = s.closedAt!;
  final sameDay = DateUtils.isSameDay(s.openedAt, closedAt);
  String part(String verb, String? name, String when) =>
      [verb, PersonNames.display(name), when].where((t) => t.isNotEmpty).join(' ');
  return [
    part('Abrió', s.openedBy, sameDay ? clockText(s.openedAt) : '${dayText(s.openedAt, now: closedAt)} ${clockText(s.openedAt)}'),
    part('Cerró', s.closedBy, clockText(closedAt)),
  ].join(' · ');
}

/// Cierre: efectivo contado (a mano o por billetes y monedas), el resultado en
/// grande mientras se cuenta y nota obligatoria si no cuadra
class _CloseForm extends StatefulWidget {
  final CashSession session;
  final CashSummary summary;
  final List<String> servicesLines;
  final Map<String, dynamic> servicesExtra;

  /// Arqueo ciego: sin lo esperado ni el resultado
  final bool blind;

  /// El resumen del turno, arriba del conteo
  final List<Widget> header;

  const _CloseForm({
    this.header = const [],
    required this.session,
    required this.summary,
    required this.servicesLines,
    required this.servicesExtra,
    this.blind = false,
  });

  @override
  State<_CloseForm> createState() => _CloseFormState();
}

class _CloseFormState extends State<_CloseForm> {
  final _counted = TextEditingController();
  final _notes = TextEditingController();
  final Map<int, int> _units = {};
  bool _byDenomination = false;
  bool _saving = false;

  @override
  void dispose() {
    _counted.dispose();
    _notes.dispose();
    super.dispose();
  }

  double? get _total {
    if (_byDenomination) return _units.entries.fold<double>(0, (s, e) => s + e.key * e.value);
    return _CashRegisterScreenState._amount(_counted.text);
  }

  Future<void> _save() async {
    final counted = _total;
    if (counted == null) {
      AppToast.showWarning(context, 'Escribe cuánto efectivo contaste.');
      return;
    }
    setState(() => _saving = true);
    try {
      final closed = await CashRegisterRepository.instance.closeSession(
        session: widget.session,
        countedAmount: counted,
        notes: _notes.text,
        blind: widget.blind,
        denominations: _byDenomination ? {for (final e in _units.entries) if (e.value > 0) e.key: e.value} : const {},
        extra: widget.servicesExtra,
      );
      if (mounted) Navigator.pop(context, closed);
    } on StateError catch (e) {
      if (mounted) {
        setState(() => _saving = false);
        AppToast.showWarning(context, e.message);
      }
    } catch (e) {
      if (mounted) {
        setState(() => _saving = false);
        AppToast.showError(context, e.toString().replaceFirst('Exception: ', ''));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final expected = widget.summary.expected;
    final counted = _total;
    final diff = countDiff(counted: counted, expected: expected, byDenomination: _byDenomination, blind: widget.blind);
    final result = diff == null ? null : cashResult(diff);
    final t = result == null ? null : ToneColors.of(context, result.tone);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final h in widget.header) ...[h, const SizedBox(height: AppSpace.md)],
        if (widget.header.isNotEmpty)
          const SectionLabel('CUENTA EL EFECTIVO', padding: EdgeInsets.fromLTRB(0, AppSpace.sm, 0, AppSpace.xs)),
        if (widget.blind)
          Text('Cuenta todo el efectivo de la caja y escribe cuánto hay.', style: AppText.body(context, color: c.inkMuted))
        else if (widget.header.isEmpty)
          Row(
            children: [
              Expanded(child: Text('Debería haber', style: AppText.body(context, color: c.inkMuted))),
              Text(CurrencyFormatter.format(expected), style: AppText.amount(context, size: AppText.sizeTitle)),
            ],
          ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          value: _byDenomination,
          onChanged: (v) => setState(() => _byDenomination = v),
          title: Text('Contar por billetes y monedas', style: AppText.body(context)),
        ),
        if (_byDenomination)
          for (final d in kCopDenominations)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 3),
              child: Row(
                children: [
                  Expanded(child: Text(CurrencyFormatter.format(d), style: AppText.body(context))),
                  QtyStepper(
                    value: _units[d] ?? 0,
                    label: CurrencyFormatter.format(d),
                    onRemove: (_units[d] ?? 0) == 0 ? null : () => setState(() => _units[d] = (_units[d] ?? 0) - 1),
                    onAdd: () => setState(() => _units[d] = (_units[d] ?? 0) + 1),
                  ),
                ],
              ),
            )
        else
          TextField(
            controller: _counted,
            autofocus: true,
            keyboardType: TextInputType.number,
            inputFormatters: MoneyInput.formatters,
            onChanged: (_) => setState(() {}),
            style: AppText.heading(context),
            decoration: const InputDecoration(labelText: 'Efectivo contado', prefixText: '\$ '),
          ),
        const SizedBox(height: AppSpace.md),
        // El resultado: una franja baja a todo el ancho (0.16.3). Mientras se cuenta por
        // billetes y no hay resultado, se ve lo que llevas en gris
        AnimatedSwitcher(
          duration: AppMotion.of(context, AppMotion.quick),
          child: result == null
              ? (_byDenomination
                  ? SizedBox(
                      key: const ValueKey('counting'),
                      width: double.infinity,
                      child: Text('Llevas ${CurrencyFormatter.format(counted ?? 0)}',
                          style: AppText.body(context, color: c.inkMuted)),
                    )
                  : const SizedBox(key: ValueKey('none'), height: 0))
              : Container(
                  key: ValueKey(result.text),
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(horizontal: AppSpace.lg, vertical: AppSpace.md),
                  decoration: BoxDecoration(color: t!.soft, borderRadius: BorderRadius.circular(AppRadius.control)),
                  child: Semantics(
                    liveRegion: true,
                    child: Row(
                      children: [
                        Expanded(child: Text(result.text, style: AppText.title(context, color: t.text))),
                        if (_byDenomination && counted != null)
                          Text('Contaste ${CurrencyFormatter.format(counted)}', style: AppText.small(context, color: t.text)),
                      ],
                    ),
                  ),
                ),
        ),
        const SizedBox(height: AppSpace.md),
        TextField(
          controller: _notes,
          textCapitalization: TextCapitalization.sentences,
          decoration: InputDecoration(
            labelText: diff != null && diff.abs() >= 1 ? 'Nota (obligatoria: explica la diferencia)' : 'Nota (opcional)',
          ),
        ),
        if (widget.servicesLines.isNotEmpty) ...[
          const SectionLabel('SERVICIOS DEL TURNO', padding: EdgeInsets.fromLTRB(0, AppSpace.lg, 0, AppSpace.xs)),
          for (final l in widget.servicesLines) Text(l, style: AppText.small(context)),
        ],
        const SizedBox(height: AppSpace.lg),
        SizedBox(
          height: 52,
          child: FilledButton(onPressed: _saving ? null : _save, child: Text(_saving ? 'Cerrando…' : 'Cerrar caja')),
        ),
      ],
    );
  }
}
