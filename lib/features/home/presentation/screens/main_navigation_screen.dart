import 'dart:async';
import '../../../services/data/services_sync.dart';
import '../../../../core/widgets/tooltip_cleaner.dart';
import 'package:flutter/foundation.dart';
import '../../../../core/services/web_update_service.dart';
import '../../../pro/data/pro_service.dart';
import '../../../pro/data/plan_choice.dart';
import '../../../pro/presentation/screens/pro_screen.dart';
import '../../../services/presentation/screens/services_tab.dart';
import '../../../team/presentation/screens/employees_screen.dart';
import '../../../../core/services/phone_alerts_service.dart';
import '../../../backup/data/auto_backup_service.dart';
import '../../../../core/theme/app_tokens.dart';
import '../../../business/presentation/active_business_scope.dart';
import '../../../../core/services/supabase_service.dart';
import 'package:flutter/material.dart';
import '../../../store/presentation/screens/store_orders_screen.dart';
import '../../../business/data/branch_repository.dart';
import '../../../business/data/transfer_repository.dart';
import '../../../team/data/shift_lead.dart';
import '../../../../core/database/app_database.dart';
import 'package:flutter/services.dart';
import '../../../dashboard/presentation/screens/dashboard_screen.dart';
import '../../../products/presentation/screens/products_list_screen.dart';
import '../../../sales/presentation/screens/sales_history_screen.dart';
import '../../../profile/presentation/screens/profile_screen.dart';
import '../../../reports/presentation/screens/reports_screen.dart';
import '../../../auth/data/auth_repository.dart';
import '../../../business/data/business_repository.dart';
import '../../../business/models/business.dart';
import '../../../business/presentation/widgets/business_selector_modal.dart';
import '../../../team/data/team_repository.dart';
import '../../../../core/services/update_service.dart';
import '../../../../core/services/notification_service.dart';
import '../../../../core/widgets/update_dialog.dart';
import '../widgets/app_menu.dart';
import '../places/places.dart';
import '../../navigation/app_pane.dart';
import '../../navigation/app_places.dart';
import '../../../sales/presentation/screens/sell_screen.dart';
import '../../../sales/data/sell_cart.dart';
import '../../../store/presentation/screens/online_store_screen.dart';
import '../widgets/app_header_bar.dart';
import '../widgets/where_things_moved_sheet.dart';
import '../widgets/global_search_dialog.dart';
import '../widgets/notifications_modal.dart';
import '../../../dashboard/presentation/widgets/stocky_floating_button.dart';
import '../../../../core/widgets/sync_banner.dart';
import '../../../../core/design/status_pill.dart';
import '../../../../core/design/app_dialog.dart';
import '../../../../core/utils/currency_formatter.dart';
import '../../../store/data/online_store_service.dart';
import '../../../store/data/store_in_use.dart';
import '../../../store/data/store_orders_repository.dart';
import 'package:intl/intl.dart';
import '../../../services/data/appointments_repository.dart';
import '../../../services/models/appointment.dart';
import '../../../services/models/service_template.dart';
import '../../../team/data/roles_repository.dart';
import '../../../../core/permissions/permissions.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show AuthState, RealtimeChannel;
import '../../../team/presentation/widgets/authorization_gate.dart';
import '../../../team/data/authorization_service.dart';
import '../../../services/models/work_schedule.dart';
import '../../../../core/widgets/app_toast.dart';
import '../../../../core/security/app_lock.dart';
import '../../../../core/security/app_lock_gate.dart';
import '../widgets/whats_new_sheet.dart';
import '../../../auth/presentation/logout_confirm.dart';

class MainNavigationScreen extends StatefulWidget {
  final String userId;
  final VoidCallback onLogout;

  const MainNavigationScreen({
    super.key,
    required this.userId,
    required this.onLogout,
  });

  @override
  State<MainNavigationScreen> createState() => _MainNavigationScreenState();
}

class _MainNavigationScreenState extends State<MainNavigationScreen> with ActiveBusinessAware {
  @override
  void onActiveBusinessChanged() => _loadNavigationContext();

  /// Al abrir o volver a la app: la persona está adentro pero la nube ya no tiene su
  /// sesión (venció y no se pudo renovar). Sin internet la sesión sigue guardada, así
  /// que esto no salta por falta de conexión.
  void _checkSessionGone() {
    final client = SupabaseService.instance.client;
    if (client != null && client.auth.currentSession == null && _authRepo.currentUser != null &&
        !SupabaseService.intentionalSignOut) {
      _showSessionClosed();
    }
  }

  /// «Tu sesión se cerró»: lo guardado en el celular se queda y sube al volver a entrar
  Future<void> _showSessionClosed() async {
    if (_sessionNoticeShown || !mounted) return;
    _sessionNoticeShown = true;
    await AppDialog.show<void>(
      context: context,
      barrierDismissible: false,
      icon: Icons.lock_clock_outlined,
      title: 'Tu sesión se cerró',
      content: const Text(
        'Vuelve a entrar para guardar tus cambios en la nube. Lo que hiciste en este equipo no se pierde: '
        'sube cuando entres con tu cuenta.',
      ),
      actions: [
        Builder(builder: (ctx) => FilledButton(onPressed: () => Navigator.pop(ctx), child: const Text('Entrar'))),
      ],
    );
    if (!mounted) return;
    AppPane.clear();
    widget.onLogout();
  }

  /// Cerrar sesión pregunta antes (0.16.1), desde el menú, Ajustes o fuera de horario
  Future<void> _logout() async {
    if (await LogoutConfirm.ask(context)) {
      AppPane.clear();
      widget.onLogout();
    }
  }

  int _currentIndex = 0;
  final _authRepo = AuthRepository.instance;
  final _businessRepo = BusinessRepository.instance;
  final _teamRepo = TeamRepository.instance;

  Business? _activeBusiness;
  String _userName = 'Comerciante';
  /// El rol de la persona en el negocio activo
  String _realRole = 'OWNER';

  /// El rol con el que se ve la app: el propio o el de «Ver como» (0.15.0)
  String get _userRole => Permissions.viewAs.value ?? _realRole;

  late final AppLifecycleListener _lifecycle;

  /// Sesión cerrada por la nube (0.18.6): se avisa una sola vez y se vuelve a entrar
  StreamSubscription<AuthState>? _sessionSub;
  bool _sessionNoticeShown = false;

  /// Web: revisa cada cierto tiempo si se publicó una versión nueva
  Timer? _webUpdateTimer;

  /// Revisa los pedidos de la tienda cada 2 minutos (por si el tiempo real se corta)
  /// y así salen también los recordatorios de 2 horas
  Timer? _ordersTimer;

  /// Compilación publicada más nueva que esta (web); null = no hay aviso
  int? _webUpdate;
  bool _webUpdating = false;

  @override
  void initState() {
    super.initState();
    _startClock.elapsedMilliseconds; // empieza a contar al abrir el marco
    // Ctrl K escucha el teclado de toda la app, no un foco que se pierde al volver
    // de otras pantallas (0.16.6, hallazgo 46)
    HardwareKeyboard.instance.addHandler(_onKey);
    AppPlace.request.addListener(_onPlaceRequest);
    Permissions.viewAs.addListener(_onViewAs);
    BranchRepository.instance.current.addListener(_onBranchChanged);
    _loadNavigationContext();
    _checkAppUpdateSilently();
    // Copia diaria de los datos en el celular; sin esperar y sin estorbar si falla.
    // También al volver a la app, por si quedó abierta varios días
    AutoBackupService.instance.runIfDue();
    _refreshPhoneAlerts();
    _sessionSub = SupabaseService.instance.client?.auth.onAuthStateChange.listen((state) {
      if (AuthRepository.sessionClosedByCloud(state.event, appLoggedIn: _authRepo.currentUser != null)) {
        _showSessionClosed();
      }
    });
    _checkSessionGone();
    _lifecycle = AppLifecycleListener(onResume: () {
      _checkSessionGone();
      AutoBackupService.instance.runIfDue();
      _refreshPhoneAlerts();
      _pullOrders();
      if (kIsWeb) _checkWebUpdate();
    });
    if (kIsWeb) {
      _webUpdateTimer = Timer.periodic(WebUpdateService.checkEvery, (_) => _checkWebUpdate());
    }
    // Con Pro Servicios aparece la pestaña Servicios
    ProService.instance.status.addListener(_onProChanged);
    // Después de actualizar: «Dónde quedó cada cosa» y «Lo nuevo», una sola vez cada uno
    Future.delayed(const Duration(seconds: 2), () async {
      if (mounted) await WhereThingsMovedSheet.showOnce(context);
      // 0.18.9: ya no abre ventana; el aviso de la novedad sale en el Inicio
      await WhatsNewSheet.prepare();
    });
    _ordersTimer = Timer.periodic(const Duration(minutes: 2), (_) => _pullOrders());
    StoreOrdersRepository.instance.unseen.addListener(_onUnseenChanged);
    StoreInUse.value.addListener(_onStoreInUseChanged);
    // En el celular, la primera vez: «Activa los avisos» (0.13.5)
    Future.delayed(const Duration(seconds: 3), _askForAlerts);
  }

  /// La tienda se prendió o se apagó: el menú muestra o quita «Pedidos de la tienda»
  void _onStoreInUseChanged() {
    if (mounted) setState(() {});
  }

  /// Pregunta a la nube si la tienda está activa; sin internet queda lo último que se supo
  Future<void> _checkStore(String businessId) async {
    try {
      await OnlineStoreService.instance.getMine(businessId);
    } catch (e) {
      debugPrint('Tienda en línea: $e');
    }
  }

  void _onUnseenChanged() {
    if (mounted) setState(() {});
    _seeOrders();
  }

  /// Si «Pedidos de la tienda» está a la vista, lo que llega ya se vio: sin número
  void _seeOrders() {
    final biz = _activeBusiness;
    if (biz == null || _currentIndex != AppPlace.pedidos || StoreOrdersRepository.instance.unseen.value == 0) return;
    StoreOrdersRepository.instance.markAllSeen(biz.id);
  }

  /// Baja los pedidos nuevos de la tienda; avisa de los nuevos y de los que esperan
  Future<void> _pullOrders() async {
    final biz = _activeBusiness;
    if (biz == null) return;
    await StoreOrdersRepository.instance.pull(biz.id);
    await AppointmentsRepository.instance.pullOnline(biz.id);
  }

  /// Conecta los avisos de pedidos con la campana y el celular (una vez por negocio)
  void _wireOrderAlerts(String businessId) {
    OrderAlerts.onNewOrder = (o) {
      final total = CurrencyFormatter.format(o.total);
      NotificationService.instance.addNotification(
        title: 'Nuevo pedido ${o.code}',
        message: '${o.name ?? 'Un cliente'} · $total. Ábrelo en Pedidos de la tienda.',
        type: NotificationType.order,
        data: {'business_id': businessId, 'quotation_id': o.id},
      );
      PhoneAlertsService.instance.showStoreOrder(id: o.id, code: o.code, name: o.name, total: total);
    };
    OrderAlerts.onReminder = (o) {
      NotificationService.instance.addNotification(
        title: '${o.name ?? 'Un cliente'} sigue esperando',
        message: 'El pedido ${o.code} lleva más de 2 horas sin abrir.',
        type: NotificationType.order,
        data: {'business_id': businessId, 'quotation_id': o.id},
      );
      PhoneAlertsService.instance.showOrderReminder(id: o.id, code: o.code, name: o.name);
    };
    OrderAlerts.onSoldTwice = (code) => NotificationService.instance.addNotification(
          title: 'El pedido $code se vendió dos veces',
          message: 'Mira cuál venta sobra y anúlala en Pedidos de la tienda.',
          type: NotificationType.order,
          data: {'business_id': businessId, 'order_code': code},
        );
    // Reserva en línea nueva: campana y celular («Nueva reserva de Ana · sáb 3:00 p. m.»)
    AppointmentsRepository.onNewBooking = (a) {
      final when = DateFormat("EEE d, h:mm a", 'es_CO').format(a.startsAt);
      NotificationService.instance.addNotification(
        title: 'Nueva reserva de ${a.customerName}',
        message: '$when · ${a.bookingAlert}',
        type: NotificationType.order,
        data: {'business_id': businessId, 'appointment_id': a.id},
      );
      PhoneAlertsService.instance.showBooking(id: a.id, name: a.customerName, when: when, services: a.servicesLabel,
          confirmed: a.status == Appointment.confirmed);
    };
    NotificationService.instance.onStoreOrder = () async {
      await StoreOrdersRepository.instance.pull(businessId);
      await AppointmentsRepository.instance.pullOnline(businessId);
    };
  }

  /// La primera vez en el celular: explica los avisos y pide el permiso del sistema.
  /// Si la persona dice que no, no se vuelve a preguntar (queda en Ajustes › Avisos).
  Future<void> _askForAlerts() async {
    final alerts = PhoneAlertsService.instance;
    if (!mounted || !alerts.isSupported || await alerts.promptShown()) return;
    await alerts.setPromptShown();
    if (await alerts.hasPermission() || !mounted) return;
    final yes = await AppDialog.show<bool>(
      context: context,
      icon: Icons.notifications_active_outlined,
      title: 'Activa los avisos',
      subtitle: 'Para no perderte nada de tu negocio:',
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final t in const [
            'Cuando llegue un pedido de tu tienda en línea',
            'Cuando un producto llegue a su mínimo',
            'El resumen de cómo te fue en el día',
            'Cuando toque cobrar un fiado o pase un proveedor',
          ])
            Padding(
              padding: const EdgeInsets.only(bottom: AppSpace.xs),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.check_circle_outline, size: 18, color: context.colors.accent),
                  const SizedBox(width: AppSpace.sm),
                  Expanded(child: Text(t, style: AppText.body(context))),
                ],
              ),
            ),
          const SizedBox(height: AppSpace.xs),
          Text('Puedes apagar cada uno cuando quieras en Ajustes › Avisos.', style: AppText.small(context)),
        ],
      ),
      actions: [
        Builder(builder: (ctx) => TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Ahora no'))),
        Builder(builder: (ctx) => FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Activar avisos'))),
      ],
    );
    if (yes == true) await alerts.ensurePermission();
  }

  void _onProChanged() {
    if (mounted) setState(() {});
  }

  /// Prepara los avisos del celular y pone al día el resumen programado
  Future<void> _refreshPhoneAlerts() async {
    final alerts = PhoneAlertsService.instance;
    await alerts.init();
    await alerts.seedDefaults();
    await alerts.refreshDailySummary();
    await alerts.refreshCashReminder();
    await alerts.refreshFirstSaleReminder();
    await alerts.refreshDebtReminders();
    await alerts.refreshVisitReminders();
  }

  // Horario de acceso (0.15.0, Pro Servicios): fuera de horario la app se bloquea
  WorkSchedule? _accessSchedule;
  Timer? _accessTimer;
  String? _accessWarned;

  bool get _outOfHours =>
      _accessSchedule != null &&
      // Sin Pro Servicios el horario queda guardado, en pausa (0.18.36)
      !ProService.instance.status.value.servicesLocked &&
      Permissions.viewAs.value == null &&
      _accessSchedule!.stateAt(DateTime.now()) != ShiftState.during;

  void _watchAccess(WorkSchedule? schedule) {
    _accessTimer?.cancel();
    _accessSchedule = schedule;
    if (schedule == null) return;
    // Cada minuto: aviso 10 minutos antes de que termine y bloqueo al terminar
    _accessTimer = Timer.periodic(const Duration(minutes: 1), (_) {
      if (!mounted || ProService.instance.status.value.servicesLocked) return;
      final now = DateTime.now();
      final shift = schedule.on(now);
      final minute = now.hour * 60 + now.minute;
      final key = '${now.year}-${now.month}-${now.day}';
      if (shift != null && minute >= shift.end - 10 && minute < shift.end && _accessWarned != key) {
        _accessWarned = key;
        AppToast.showWarning(context, 'Tu horario termina a las ${ShiftTime.clock(shift.end)}. Termina lo que estás haciendo.');
      }
      setState(() {});
    });
  }

  RealtimeChannel? _authChannel;
  final Set<String> _authShown = {};

  void _wireAuthorizations(String businessId, String role) {
    _authChannel?.unsubscribe();
    _authChannel = null;
    if (!Permissions.can(role, Perm.authorize)) return;
    final service = AuthorizationService.instance;
    void prompt(AuthRequest r) {
      if (!mounted || r.requestedBy == service.myUserId || !_authShown.add(r.id)) return;
      AuthorizationPrompt.show(context, r);
    }

    _authChannel = service.listen(businessId, prompt);
    // Las que llegaron con la app cerrada y siguen esperando
    service.pendingFor(businessId).then((list) => list.forEach(prompt)).catchError((_) {});
  }

  /// Empieza o termina «Ver como»: se redibuja todo con ese rol
  void _onViewAs() {
    if (!mounted) return;
    // «Ver como»: lo abierto en el panel era del rol de antes
    AppPane.clear();
    setState(() {});
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onKey);
    AppPlace.request.removeListener(_onPlaceRequest);
    Permissions.viewAs.removeListener(_onViewAs);
    BranchRepository.instance.current.removeListener(_onBranchChanged);
    _authChannel?.unsubscribe();
    _sessionSub?.cancel();
    _accessTimer?.cancel();
    _lifecycle.dispose();
    _webUpdateTimer?.cancel();
    _ordersTimer?.cancel();
    StoreOrdersRepository.instance.unseen.removeListener(_onUnseenChanged);
    StoreInUse.value.removeListener(_onStoreInUseChanged);
    ProService.instance.status.removeListener(_onProChanged);
    NotificationService.instance.stopRealtimeSalesListening();
    ServicesSync.instance.stop();
    super.dispose();
  }

  /// Cuánto tarda en verse el negocio al abrir (0.16.8, #42): sale en la consola
  static final _startClock = Stopwatch()..start();
  static bool _startLogged = false;

  Future<void> _loadNavigationContext() async {
    final user = _authRepo.currentUser;
    if (user != null) {
      _userName = user.displayName.isNotEmpty ? user.displayName : user.email.split('@')[0];
      final biz = await _businessRepo.getActiveBusiness(widget.userId, user.email);
      String role = 'OWNER';
      if (biz != null) {
        // Roles del negocio (0.15.0): antes de leer el de la persona
        await RolesRepository.instance.apply(biz.id);
        role = await _teamRepo.getUserRoleInBusiness(
          businessId: biz.id,
          userId: user.id,
          userEmail: user.email,
        );
        // Sedes (0.18.0): la elegida o la de la persona; luego se ponen al día con la nube
        await _useBranches(biz.id, role, user.email);
        // Iniciar escucha de ventas en tiempo real si hay negocio activo
        NotificationService.instance.startRealtimeSalesListening(
          businessId: biz.id,
          onRemoteSale: () => SupabaseService.instance.syncFromCloud(user.id, user.email),
        );
        // Servicios al día entre equipos (0.18.33)
        biz.serviceType == null ? ServicesSync.instance.stop() : ServicesSync.instance.listen(biz.id);
        // Estado Pro del negocio: decide si se ve el módulo Servicios (Pro Servicios)
        ProService.instance.refresh(biz.id).then((_) => PhoneAlertsService.instance.refreshDebtReminders());
        // Pedidos de la tienda: aviso al llegar y número en Ventas (0.13.5)
        _wireOrderAlerts(biz.id);
        await StoreInUse.open(biz.id);
        unawaited(_checkStore(biz.id));
        StoreOrdersRepository.instance.pull(biz.id);
        // Autorizaciones (0.15.0): a quien puede autorizar le llegan al instante
        _wireAuthorizations(biz.id, role);
        // Horario de acceso (0.15.0)
        _watchAccess(await _teamRepo.myAccessSchedule(businessId: biz.id, userId: user.id, userEmail: user.email));
        AppointmentsRepository.instance.pullOnline(biz.id);
      }
      if (!_startLogged && biz != null) {
        _startLogged = true;
        debugPrint('Arranque: negocio listo en ${_startClock.elapsedMilliseconds} ms');
      }
      if (mounted) {
        // Otro negocio: lo abierto en el panel era del anterior
        if (_activeBusiness?.id != biz?.id) AppPane.clear();
        setState(() {
          _activeBusiness = biz;
          _realRole = role;
          Permissions.current = role;
          // Al cambiar de negocio se sale de «Ver como»
          Permissions.viewAs.value = null;
        });
        if (biz != null) unawaited(_openChosenPlan(biz, role));
      }
    }
  }

  /// Escogió un plan en la página principal (0.18.35): con el negocio listo se abre Pro con
  /// ese plan marcado, una sola vez. Solo al dueño: a quien entra al equipo no le toca pagar.
  Future<void> _openChosenPlan(Business biz, String role) async {
    final choice = await PlanChoice.take();
    if (choice == null || role != Permissions.owner || !mounted) return;
    // El menú y el panel ya tienen que estar dibujados para abrir adentro
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted) return;
    await ProScreen.open(context, biz, choice: choice);
  }

  /// Sedes del negocio: el cajero queda en la suya; el dueño y los administradores
  /// retoman la que tenían elegida. Al cambiar de sede la cuenta de Vender empieza
  /// de cero (lo de otra sede no se mezcla), igual que al cambiar de negocio.
  Future<void> _useBranches(String businessId, String role, String email) async {
    final branches = BranchRepository.instance;
    String? mine;
    try {
      final db = await AppDatabase.instance.database;
      final rows = await db.query('business_members',
          columns: ['branch_id'], where: 'business_id = ? AND LOWER(email) = ?', whereArgs: [businessId, email.toLowerCase()], limit: 1);
      mine = rows.isEmpty ? null : rows.first['branch_id'] as String?;
    } catch (_) {}
    await branches.use(businessId, role: role, memberBranchId: mine);
    // Encargado de turno y traslados que llegan (0.18.5): los dice la nube
    ShiftLead.clear();
    ShiftLead.load(businessId, email);
    branches.refresh().then((_) async {
      await branches.use(businessId, role: role, memberBranchId: mine);
      await TransferRepository.instance.refreshIncoming(businessId);
    });
  }

  void _onBranchChanged() {
    final biz = _activeBusiness;
    if (biz != null) TransferRepository.instance.refreshIncoming(biz.id);
    final cart = SellCart.instance;
    if (cart.lines.isNotEmpty || cart.held.isNotEmpty) cart.reset();
    if (mounted) setState(() {});
  }

  Future<void> _handleSelectBusiness() async {
    final changed = await BusinessSelectorModal.show(
      context,
      userId: widget.userId,
      onLogout: widget.onLogout,
    );
    if (changed == true) {
      _loadNavigationContext();
    }
  }

  void _checkAppUpdateSilently() {
    Future.delayed(const Duration(seconds: 4), () async {
      if (kIsWeb) {
        if (await WebUpdateService.instance.takeJustUpdated() && mounted) {
          AppToast.showSuccess(context, 'Listo, ya tienes lo último.');
        }
        _checkWebUpdate();
        return;
      }
      try {
        final update = await UpdateService.instance.checkForUpdate();
        if (update.hasUpdate && mounted) {
          UpdateDialog.show(context, update);
        }
      } catch (_) {}
    });
  }

  /// Web: si hay una versión publicada más nueva, sale la tarjeta de arriba
  Future<void> _checkWebUpdate() async {
    if (_webUpdate != null) return;
    final build = await WebUpdateService.instance.checkForNewVersion();
    if (build == null || !mounted) return;
    setState(() => _webUpdate = build);
  }

  Future<void> _updateWeb() async {
    final build = _webUpdate;
    if (build == null || _webUpdating) return;
    if (!await keepSaleBeforeUpdate(context, SellCart.instance) || !mounted) return;
    setState(() => _webUpdating = true);
    await WebUpdateService.instance.reloadToLatest(build);
  }

  /// Dónde va la tarjeta: arriba a la derecha en el computador y a lo ancho en el celular.
  /// En Vender y en Caja va más abajo, para no tapar el buscador ni «Cerrar caja». Con una
  /// cuenta a medias en Vender no sale: vuelve al terminar o al cambiar de lugar.
  Widget _updateNotice(bool isWide) => ListenableBuilder(
        listenable: SellCart.instance,
        builder: (context, _) {
          final selling = _currentIndex == AppPlace.vender;
          if (selling && !_webUpdating && SellCart.instance.lines.isNotEmpty) return const SizedBox.shrink();
          return Padding(
            padding: EdgeInsets.only(
              top: (selling || _currentIndex == AppPlace.caja ? 64 : 0) + (Permissions.viewAs.value != null ? 52 : 0),
            ),
            child: UpdateNotice(
              compact: !isWide,
              updating: _webUpdating,
              onLater: () => setState(() => _webUpdate = null),
              onUpdate: _updateWeb,
            ),
          );
        },
      );

  /// Lugares que ya se abrieron: se construyen la primera vez y luego conservan su estado
  final Set<int> _opened = {AppPlace.inicio};

  final _scaffoldKey = GlobalKey<ScaffoldState>();

  /// El panel es el mismo en computador y celular: al cambiar el ancho de la ventana
  /// se mueve sin perder lo abierto (una entrada de mercancía a medias, por ejemplo)
  final _paneHostKey = GlobalKey(debugLabel: 'panel-host');

  /// Otra pantalla pidió ir a un lugar (por ejemplo, «Vender» desde un producto)
  void _onPlaceRequest() {
    final id = AppPlace.request.value;
    if (id == null || !mounted) return;
    AppPlace.request.value = null;
    Navigator.of(context).popUntil((r) => r.isFirst);
    _navigateToTab(id);
  }

  Future<void> _navigateToTab(int index) async {
    // Lo abierto en el panel se cierra al ir a otro lugar del menú; si tiene cambios
    // sin guardar, esa pantalla pregunta y, si se queda, no se cambia de lugar
    if (!await AppPane.closeAll() || !mounted) return;
    // Al cambiar de lugar no queda ninguna ayuda del mouse pegada (0.16.3)
    TooltipCleaner.clear();
    setState(() {
      _currentIndex = index;
      _opened.add(index);
    });
    _seeOrders();
  }

  /// Servicios está en el menú con Pro Servicios y en los negocios de servicios (los que
  /// eligieron ese tipo al crearse o ya lo usan). Sin el plan, adentro se ve qué trae
  bool get _showServices {
    final b = _activeBusiness;
    return ProService.instance.status.value.services ||
        (b != null && (b.servicesEnabled || ServiceTemplate.suggestedFor(b.icon) != null));
  }

  /// Ajustes › Equipo, donde se agregan las personas que hacen los servicios
  Future<void> _openTeam() async {
    final biz = _activeBusiness;
    if (biz == null) return;
    await AppPane.open(context, (_) => EmployeesScreen(business: biz));
  }

  /// Ctrl K (o Cmd K) abre el buscador si esta pantalla es la de arriba
  bool _onKey(KeyEvent event) {
    if (event is! KeyDownEvent || event.logicalKey != LogicalKeyboardKey.keyK) return false;
    final keys = HardwareKeyboard.instance;
    if (!keys.isControlPressed && !keys.isMetaPressed) return false;
    if (!mounted || !(ModalRoute.of(context)?.isCurrent ?? true)) return false;
    // Nada por encima del bloqueo con PIN ni fuera del horario de acceso
    if (AppLock.instance.locked.value || _outOfHours) return false;
    _openSearch();
    return true;
  }

  void _openSearch() => GlobalSearchDialog.show(
        context,
        businessId: _activeBusiness?.id,
        userRole: _userRole,
        onNavigateToTab: _navigateToTab,
      );

  void _openNotifications() => NotificationsModal.show(context: context, onNavigateToTab: _navigateToTab);

  /// «Nueva venta» del encabezado: lleva a Vender. Si ya se está cobrando algo, esa
  /// cuenta pasa a En espera y queda una vacía (0.16.6, decisión D2, hallazgo 22).
  void _newSale() {
    final cart = SellCart.instance;
    if (_currentIndex == AppPlace.vender && !cart.isEmpty) {
      cart.hold();
      AppToast.showInfo(context, 'La cuenta anterior quedó en espera. Esta es una venta nueva.');
      return;
    }
    _navigateToTab(AppPlace.vender);
  }

  /// El lugar con ese número. Todos se identifican con el número de [AppPlace].
  Widget _placeBody(int id) => switch (id) {
        AppPlace.inicio => DashboardScreen(
            userId: widget.userId,
            onNavigateToTab: _navigateToTab,
            onLogout: widget.onLogout,
          ),
        AppPlace.vender => _activeBusiness == null
            ? const SizedBox.shrink()
            : SellScreen(key: ValueKey('sell-${_activeBusiness!.id}'), business: _activeBusiness!, role: _userRole),
        AppPlace.ventas => SalesHistoryScreen(businessId: null, userRole: _userRole),
        AppPlace.pedidos => _activeBusiness == null
            ? const SizedBox.shrink()
            : StoreOrdersScreen(key: ValueKey('orders-${_activeBusiness!.id}'), business: _activeBusiness!, role: _userRole),
        AppPlace.caja => CashPlace(business: _activeBusiness, role: _userRole),
        AppPlace.servicios => _showServices
            ? ServicesTab(business: _activeBusiness, userRole: _userRole, onOpenTeam: _openTeam)
            : const SizedBox.shrink(),
        AppPlace.productos => ProductsListScreen(
            userId: widget.userId,
            onLogout: widget.onLogout,
            userRole: _userRole,
            onOpenStock: () => _navigateToTab(AppPlace.stock),
          ),
        AppPlace.stock => ProductsListScreen(
            userId: widget.userId,
            onLogout: widget.onLogout,
            userRole: _userRole,
            mode: ProductsListMode.stock,
          ),
        AppPlace.personas => PeoplePlace(business: _activeBusiness, role: _userRole),
        AppPlace.tienda => _activeBusiness == null
            ? const SizedBox.shrink()
            : OnlineStoreScreen(key: ValueKey('store-${_activeBusiness!.id}'), business: _activeBusiness!, embedded: true),
        AppPlace.reportes => ReportsTab(userRole: _userRole),
        _ => ProfileScreen(onLogout: widget.onLogout),
      };

  static const _allPlaces = [
    AppPlace.inicio, AppPlace.productos, AppPlace.ventas, AppPlace.ajustes, AppPlace.reportes, AppPlace.servicios,
    AppPlace.vender, AppPlace.caja, AppPlace.stock, AppPlace.personas, AppPlace.tienda,
    AppPlace.pedidos,
  ];

  @override
  Widget build(BuildContext context) {
    // Bloqueo con PIN o huella (0.16.0, fase 6): tapa la app sin cerrarla
    return AppLockGate(
      title: _activeBusiness?.name,
      onUsePassword: () async => widget.onLogout(),
      child: _content(context),
    );
  }

  Widget _content(BuildContext context) {
    // Fuera de su horario de acceso: la app se bloquea hasta su próximo turno
    if (_outOfHours) {
      return _OutOfHours(schedule: _accessSchedule!, businessName: _activeBusiness?.name, onLogout: _logout);
    }
    // Si la persona deja de poder ver el lugar (rol o plan), vuelve a Inicio
    final place = AppPlace.byId(_currentIndex);
    if (_currentIndex != AppPlace.ajustes && !place.visibleFor(role: _userRole, services: _showServices)) {
      _currentIndex = AppPlace.inicio;
    }
    final current = AppPlace.byId(_currentIndex);
    final stack = IndexedStack(
      index: _allPlaces.indexOf(_currentIndex),
      children: [
        for (final id in _allPlaces) _opened.contains(id) ? _placeBody(id) : const SizedBox.shrink(),
      ],
    );
    final showStocky = _currentIndex != AppPlace.ajustes && _currentIndex != AppPlace.reportes;
    final title = _currentIndex == AppPlace.inicio ? (_activeBusiness?.name ?? 'Inicio') : current.label;

    // La sede a la vista (0.18.14): con sedes, el encabezado dice en cuál se está trabajando
    String? subtitle() {
      final branches = BranchRepository.instance;
      if (!branches.hasBranches || _activeBusiness == null) return current.subtitle;
      return _currentIndex == AppPlace.inicio
          ? '${branches.scopeName} · ${current.subtitle}'
          : branches.withScope(_activeBusiness!.name);
    }

    Widget header(bool compact) => AnimatedBuilder(
          animation: Listenable.merge([NotificationService.instance, BranchRepository.instance]),
          builder: (context, _) => AppHeaderBar(
            title: title,
            subtitle: subtitle(),
            compact: compact,
            business: _activeBusiness,
            alertCount: NotificationService.instance.unreadCount,
            menuBadge: StoreOrdersRepository.instance.unseen.value,
            onMenuTap: () {
              TooltipCleaner.clear();
              _scaffoldKey.currentState?.openDrawer();
            },
            onSearchTap: _openSearch,
            onNotificationsTap: _openNotifications,
            onNewSale: _newSale,
            onCashTap: () => _navigateToTab(AppPlace.caja),
          ),
        );

    AppMenu menu({required bool inDrawer}) => AppMenu(
          selectedId: _currentIndex,
          onSelect: (id) {
            if (inDrawer) Navigator.of(context).maybePop();
            _navigateToTab(id);
          },
          business: _activeBusiness,
          userName: _userName,
          userRole: _userRole,
          services: _showServices,
          onSelectBusiness: () {
            if (inDrawer) Navigator.of(context).maybePop();
            _handleSelectBusiness();
          },
          onLogout: _logout,
          inDrawer: inDrawer,
          // Pedidos de la tienda sin ver (0.13.5)
          badges: {
            if (StoreOrdersRepository.instance.unseen.value > 0)
              AppPlace.pedidos: (count: StoreOrdersRepository.instance.unseen.value, tone: AppTone.info),
          },
        );

    return Focus(
        autofocus: true,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final isWide = constraints.maxWidth >= 850;
            final body = Stack(
              children: [
                stack,
                // Aviso de la nube: sin conexión o cambios con error (abajo al centro-izquierda)
                Positioned(
                  left: isWide ? AppSpace.xl : AppSpace.md,
                  right: isWide ? 260 : 96,
                  bottom: (isWide ? AppSpace.xl : AppSpace.lg) + MediaQuery.of(context).padding.bottom,
                  child: const Align(alignment: Alignment.bottomLeft, child: SyncBanner()),
                ),
                // «Ver como» (0.15.0): franja arriba con «Salir»
                if (Permissions.viewAs.value != null)
                  Positioned(
                    top: AppSpace.sm,
                    left: 0,
                    right: 0,
                    child: Center(child: _ViewAsBanner(role: Permissions.viewAs.value!)),
                  ),
                if (_webUpdate != null)
                  Positioned(
                    top: AppSpace.md,
                    left: isWide ? null : AppSpace.md,
                    right: isWide ? AppSpace.xl : AppSpace.md,
                    child: _updateNotice(isWide),
                  ),
                // Stocky abajo a la derecha (no en Ajustes ni Reportes). En Vender se
                // esconde mientras haya productos en el carrito: no tapa «Cobrar» (0.16.3)
                if (showStocky)
                  Positioned(
                    right: isWide ? AppSpace.xl : AppSpace.lg,
                    bottom: (isWide ? AppSpace.xl : AppSpace.lg) + MediaQuery.of(context).padding.bottom,
                    child: ListenableBuilder(
                      listenable: SellCart.instance,
                      builder: (context, _) => _currentIndex == AppPlace.vender && SellCart.instance.lines.isNotEmpty
                          ? const SizedBox.shrink()
                          : StockyFloatingButton(
                              businessId: _activeBusiness?.id,
                              onNavigateToTab: _navigateToTab,
                              compact: !isWide,
                              tips: _currentIndex != AppPlace.caja,
                            ),
                    ),
                  ),
              ],
            );

            if (isWide) {
              return Scaffold(
                key: _scaffoldKey,
                body: Row(
                  children: [
                    menu(inDrawer: false),
                    // Panel (0.16.7): el detalle de un producto, Equipo, etc. se abren
                    // aquí, con el menú a la izquierda
                    Expanded(child: AppPaneHost(key: _paneHostKey, home: Column(children: [header(false), Expanded(child: body)]))),
                  ],
                ),
              );
            }

            // Celular: el mismo menú, que se abre con ☰ (sin barra de pestañas abajo)
            return Scaffold(
              key: _scaffoldKey,
              // Escape cierra el menú (0.16.7, hallazgo 60)
              drawer: Drawer(
                width: 304,
                child: CallbackShortcuts(
                  bindings: {
                    const SingleActivator(LogicalKeyboardKey.escape): () => _scaffoldKey.currentState?.closeDrawer(),
                  },
                  child: Focus(autofocus: true, child: menu(inDrawer: true)),
                ),
              ),
              // En el celular lo abierto en el panel tapa el encabezado, como una
              // pantalla completa; el menú ☰ sigue en su lugar
              body: AppPaneHost(key: _paneHostKey, home: Column(children: [header(true), Expanded(child: body)])),
            );
          },
        ),
    );
  }
}

/// Franja de «Ver como»: recuerda con qué rol se está viendo la app y deja salir
class _ViewAsBanner extends StatelessWidget {
  final String role;
  const _ViewAsBanner({required this.role});

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Material(
      color: c.ink,
      borderRadius: BorderRadius.circular(AppRadius.pill),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(AppSpace.md, 4, 4, 4),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.visibility_outlined, size: 16, color: c.surface),
            const SizedBox(width: AppSpace.sm),
            Flexible(
              child: Text('Estás viendo la app como ${Permissions.labelOf(role)}',
                  overflow: TextOverflow.ellipsis, style: AppText.small(context, weight: FontWeight.w600, color: c.surface)),
            ),
            const SizedBox(width: AppSpace.sm),
            TextButton(
              style: TextButton.styleFrom(foregroundColor: c.surface, visualDensity: VisualDensity.compact),
              onPressed: () => Permissions.viewAs.value = null,
              child: const Text('Salir'),
            ),
          ],
        ),
      ),
    );
  }
}

/// Fuera del horario de acceso (0.15.0): qué días y horas puede entrar, y salir
class _OutOfHours extends StatelessWidget {
  final WorkSchedule schedule;
  final String? businessName;
  final VoidCallback onLogout;

  const _OutOfHours({required this.schedule, required this.businessName, required this.onLogout});

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final today = schedule.on(DateTime.now());
    return Scaffold(
      backgroundColor: c.paper,
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Padding(
              padding: const EdgeInsets.all(AppSpace.xl),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.schedule_outlined, size: 48, color: c.accent),
                  const SizedBox(height: AppSpace.md),
                  Text('Estás fuera de tu horario', textAlign: TextAlign.center, style: AppText.heading(context)),
                  const SizedBox(height: AppSpace.sm),
                  Text(
                    today == null
                        ? 'Hoy no tienes turno${businessName == null ? '' : ' en $businessName'}.'
                        : 'Hoy puedes usar la app de ${today.label}.',
                    textAlign: TextAlign.center,
                    style: AppText.bodyLarge(context, color: c.inkMuted),
                  ),
                  const SizedBox(height: AppSpace.sm),
                  Text('Tu horario: ${schedule.describe()}', textAlign: TextAlign.center, style: AppText.small(context)),
                  const SizedBox(height: AppSpace.xl),
                  OutlinedButton.icon(
                    onPressed: onLogout,
                    icon: const Icon(Icons.logout_outlined, size: 18),
                    label: const Text('Cerrar sesión'),
                  ),
                  const SizedBox(height: AppSpace.md),
                  Text('Si necesitas entrar ahora, pídeselo al dueño.', style: AppText.caption(context)),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Aviso de versión nueva en la web (0.18.28): una tarjeta compacta que flota arriba, sin
/// empujar la pantalla. En el celular va a lo ancho, con los botones debajo.
class UpdateNotice extends StatelessWidget {
  final VoidCallback onLater;
  final VoidCallback onUpdate;

  /// Bajando la versión nueva: puede tardar unos segundos
  final bool updating;
  final bool compact;

  const UpdateNotice({super.key, required this.onLater, required this.onUpdate, this.updating = false, this.compact = false});

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = ToneColors.of(context, AppTone.accent);
    final icon = Container(
      width: 40,
      height: 40,
      decoration: BoxDecoration(color: t.soft, borderRadius: BorderRadius.circular(AppRadius.control)),
      child: Icon(Icons.download_outlined, size: 20, color: t.strong),
    );
    final text = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text('Stockealo tiene novedades', style: AppText.body(context, weight: FontWeight.w700)),
        Text('Actualiza para usarlas. Tarda unos segundos.', style: AppText.small(context, color: c.inkMuted)),
      ],
    );
    final buttons = Wrap(
      alignment: WrapAlignment.end,
      spacing: AppSpace.xs,
      children: [
        TextButton(onPressed: updating ? null : onLater, child: const Text('Más tarde')),
        FilledButton(onPressed: updating ? null : onUpdate, child: Text(updating ? 'Actualizando…' : 'Actualizar')),
      ],
    );
    return Semantics(
      container: true,
      liveRegion: true,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: compact ? double.infinity : 600),
        child: Material(
        color: c.surface,
        elevation: 8,
        shadowColor: Colors.black.withValues(alpha: 0.35),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppRadius.card), side: BorderSide(color: c.line)),
        child: Padding(
          padding: const EdgeInsets.all(AppSpace.md),
          child: compact
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(children: [icon, const SizedBox(width: AppSpace.md), Expanded(child: text)]),
                    const SizedBox(height: AppSpace.sm),
                    Align(alignment: Alignment.centerRight, child: buttons),
                  ],
                )
              : Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [icon, const SizedBox(width: AppSpace.md), Flexible(child: text), const SizedBox(width: AppSpace.lg), buttons],
                ),
        ),
      ),
      ),
    );
  }
}

/// Antes de recargar con una venta a medias (0.18.28): pasa a «En espera» y se actualiza.
/// true si se puede seguir; espera a que la venta quede guardada.
Future<bool> keepSaleBeforeUpdate(BuildContext context, SellCart cart) async {
  if (cart.isEmpty || cart.practice) return true;
  final ok = await AppDialog.confirm(
    context: context,
    title: 'Tienes una venta sin cobrar',
    message: 'La cuenta de ${CurrencyFormatter.format(cart.total)} pasa a «En espera». Después de actualizar la retomas desde Vender.',
    confirmText: 'Guardar y actualizar',
    cancelText: 'Ahora no',
  );
  if (!ok) return false;
  if (await cart.hold()) return true;
  if (context.mounted) AppToast.showError(context, 'No se pudo guardar la venta. Cóbrala o anótala antes de actualizar.');
  return false;
}
