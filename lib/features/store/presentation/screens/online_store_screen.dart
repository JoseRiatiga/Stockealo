import 'package:flutter/material.dart';
import '../../../products/models/product.dart';
import '../../../../core/utils/app_clipboard.dart';
import '../../../business/models/ticket_info.dart';
import '../../../dashboard/presentation/widgets/stocky_floating_button.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../../core/design/content_width.dart';
import '../../../../core/design/phone_field.dart';
import '../../../../core/design/primary_action_button.dart';
import '../../../../core/design/pro_crown.dart';
import '../../../../core/services/supabase_service.dart';
import '../../../../core/theme/app_tokens.dart';
import '../../../../core/utils/countries.dart';
import '../../../../core/widgets/app_toast.dart';
import '../../../auth/data/auth_repository.dart';
import '../../../business/models/business.dart';
import '../../../pro/data/pro_service.dart';
import '../../../pro/presentation/widgets/pro_upsell_sheet.dart';
import '../../data/online_store_service.dart';
import '../../../../core/design/status_pill.dart';
import '../../../products/data/product_image_service.dart';
import '../../../../core/design/filter_tabs.dart';
import 'package:image_picker/image_picker.dart';
import '../../../../core/design/app_card.dart';
import '../../../../store_web/store_page.dart';
import '../../../products/data/product_repository.dart';
import '../../../../core/services/maintenance_service.dart';
import '../../../services/models/work_schedule.dart';
import '../../../services/data/services_repository.dart';
import '../../data/booking_service.dart';
import '../widgets/booking_settings_sheet.dart';
import '../../../../core/design/app_time_picker.dart';
import '../../../../core/design/app_dialog.dart';
import '../../../products/data/product_templates.dart';
import '../widgets/store_qr_sheet.dart';
import '../widgets/store_map.dart';
import '../../../../core/design/choice_box.dart';
import '../../../../core/utils/money_input.dart';
import '../../../business/data/business_repository.dart';
import 'store_stats_screen.dart';
import 'store_coupons_screen.dart';
import '../../../home/navigation/app_pane.dart';

/// Tienda en línea (lugar del menú): publica el catálogo en stockealo.online/tienda/<slug> con
/// carrito; los pedidos llegan por WhatsApp (Stockealo Pro).
class OnlineStoreScreen extends StatefulWidget {
  final Business business;

  /// Dentro del marco de la app (lugar del menú): sin barra propia, el encabezado único pone el título
  final bool embedded;

  const OnlineStoreScreen({super.key, required this.business, this.embedded = false});

  @override
  State<OnlineStoreScreen> createState() => _OnlineStoreScreenState();
}

class _OnlineStoreScreenState extends State<OnlineStoreScreen> {
  final _service = OnlineStoreService.instance;
  final _slugController = TextEditingController();
  /// WhatsApp de pedidos con prefijo (+573001234567); null si está vacío o mal escrito
  String? _whatsapp;
  String? _initialWhatsapp;
  final _welcomeController = TextEditingController();
  final _heroController = TextEditingController();
  final _paymentController = TextEditingController();

  /// Domicilios (0.18.22): costo fijo o se acuerda, y la nota para el cliente
  final _deliveryFeeController = TextEditingController();
  final _deliveryNoteController = TextEditingController();
  bool _fixedDeliveryFee = true;

  /// Hashtags propios para Instagram (0.16.0, fase 3)
  final _hashtagsController = TextEditingController();
  String _template = StoreTemplate.classic;

  /// Personalizar tienda (0.16.0): color, modo oscuro, destacados y horario
  StoreLook _look = StoreLook.none;

  OnlineStoreConfig? _saved;
  bool _enabled = true;
  bool _showStock = false;
  bool _heroPhotos = true;

  /// Portada (0.15.0): fotos de productos (solo Moda), foto propia o sin foto
  String _cover = _coverProducts;
  String? _coverUrl;
  bool _uploadingCover = false;
  static const _coverProducts = 'PRODUCTOS';
  static const _coverOwn = 'PROPIA';
  static const _coverNone = 'NINGUNA';
  bool _pro = false;
  bool _cloudSync = true;
  bool _loading = true;
  bool _saving = false;
  String? _loadError;

  /// Rediseño 0.18.10 (boceto aprobado): secciones que se abren y se cierran. Una
  /// tienda sin publicar abre «Lo básico»; una publicada, todo cerrado.
  Set<String> _open = {};

  /// Dirección del local escrita aquí (la de «Datos del recibo»: una sola)
  String? _addressOverride;
  final _addressController = TextEditingController();
  bool _savingAddress = false;
  bool _locating = false;

  /// Reservas en línea (0.18.15): sus ajustes y si hay algún horario (negocio o empleado)
  BookingRules? _booking;
  bool _hasSchedule = true;
  bool _savingBooking = false;

  @override
  void initState() {
    super.initState();
    ProService.instance.status.addListener(_onProChanged);
    ProService.instance.refresh(widget.business.id);
    _pro = ProService.instance.status.value.active;
    _load();
  }

  void _onProChanged() {
    if (mounted) setState(() => _pro = ProService.instance.status.value.active);
  }

  @override
  void dispose() {
    ProService.instance.status.removeListener(_onProChanged);
    _slugController.dispose();
    _addressController.dispose();
    _welcomeController.dispose();
    _heroController.dispose();
    _paymentController.dispose();
    _deliveryFeeController.dispose();
    _deliveryNoteController.dispose();
    _hashtagsController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _loadError = null;
    });
    try {
      final cloud = await SupabaseService.instance.isCloudSyncEnabled();
      final saved = await _service.getMine(widget.business.id);
      if (!mounted) return;
      setState(() {
        _cloudSync = cloud;
        _saved = saved;
        _slugController.text = saved?.slug ?? OnlineStoreService.suggestSlug(widget.business.name);
        _initialWhatsapp = saved != null ? '+${saved.whatsapp}' : AuthRepository.instance.currentUser?.phone?.trim();
        _whatsapp = PhoneNumbers.toE164(_initialWhatsapp ?? '', country: countryByCode(widget.business.country));
        _welcomeController.text = saved?.welcome ?? '';
        _enabled = saved?.enabled ?? true;
        _showStock = saved?.showStock ?? false;
        _heroPhotos = saved?.heroPhotos ?? true;
        // Sin tienda todavía: la plantilla y el aviso +18 que le quedan a su tipo de negocio
        final suggested = ProductTemplate.suggestedFor(widget.business.icon);
        _template = saved?.template ?? suggested?.storeTemplate ?? StoreTemplate.classic;
        _coverUrl = saved?.heroImageUrl;
        _cover = _coverUrl != null
            ? _coverOwn
            : (_template == StoreTemplate.fashion && _heroPhotos ? _coverProducts : _coverNone);
        _heroController.text = saved?.heroTitle ?? '';
        _look = saved?.look ?? StoreLook(adult: suggested?.adult ?? false);
        _open = saved == null ? {'basics'} : {};
        _paymentController.text = _look.payment ?? '';
        _fixedDeliveryFee = !_look.delivery || _look.deliveryFee != null;
        _deliveryFeeController.text = _look.deliveryFee == 0 ? '0' : MoneyInput.text(_look.deliveryFee ?? 0);
        _deliveryNoteController.text = _look.deliveryNote ?? '';
        _hashtagsController.text = _look.hashtags.join(' ');
        _cleanSignature = _signature;
      });
      if (saved != null && ProService.instance.status.value.services) await _loadBooking();
    } catch (e) {
      if (mounted) setState(() => _loadError = '$e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  /// Horarios (del equipo) y ajustes de reservas (de la nube); si la nube falla, la
  /// tienda se sigue editando igual. Devuelve el motivo si no se pudieron leer los ajustes.
  Future<String?> _loadBooking() async {
    final repo = ServicesRepository.instance;
    final business = await repo.globalSchedule(widget.business.id);
    final staff = await repo.getStaff(widget.business.id, where: StaffWhere.all);
    if (mounted) {
      setState(() =>
          _hasSchedule = BookingRules.anySchedule(business, [for (final s in staff) WorkSchedule.decode(s.schedule)]));
    }
    try {
      final rules = await BookingService.instance.mine(widget.business.id);
      if (mounted) setState(() => _booking = rules);
      return rules == null ? 'Primero publica tu tienda.' : null;
    } on BookingException catch (e) {
      return e.message;
    } catch (e) {
      debugPrint('Reservas: $e');
      return 'No se pudieron leer las reservas. Revisa tu conexión e inténtalo de nuevo.';
    }
  }

  Future<void> _editBooking() async {
    if (_saved == null) {
      AppToast.showWarning(context, 'Primero publica tu tienda.');
      return;
    }
    // Sin los ajustes reales no se abre: guardar los de fábrica pisaría los del negocio
    final error = await _loadBooking();
    if (!mounted) return;
    final current = _booking;
    if (error != null || current == null) {
      AppToast.showError(context, error ?? 'No se pudieron leer las reservas.');
      return;
    }
    final picked = await BookingSettingsSheet.show(context, initial: current, hasSchedule: _hasSchedule);
    if (picked == null || !mounted) return;
    if (!_hasSchedule) {
      final ok = await AppDialog.confirm(
        context: context,
        title: '¿Guardar sin horario?',
        message: 'La tienda no ofrecerá horas para reservar hasta que pongas el horario del negocio o de tus empleados '
            'en Servicios › Empleados.',
        confirmText: 'Guardar igual',
      );
      if (!ok || !mounted) return;
    }
    setState(() => _savingBooking = true);
    try {
      final saved = await BookingService.instance.saveMine(widget.business.id, picked);
      if (!mounted) return;
      setState(() => _booking = saved);
      AppToast.showSuccess(context, 'Reservas guardadas.');
    } on BookingException catch (e) {
      if (mounted) AppToast.showError(context, e.message);
    } finally {
      if (mounted) setState(() => _savingBooking = false);
    }
  }

  Future<void> _turnOnCloud() async {
    await SupabaseService.instance.setCloudSyncEnabled(true);
    if (mounted) setState(() => _cloudSync = true);
    final result = await SupabaseService.instance.syncToCloud();
    if (mounted) {
      AppToast.show(
        context,
        message: result.success ? 'Listo: tus productos se están subiendo a la nube.' : 'No se pudieron subir ahora; se reintentará solo.',
        type: result.success ? ToastType.success : ToastType.warning,
      );
    }
  }

  Future<void> _save() async {
    FocusScope.of(context).unfocus();
    final slug = _slugController.text.trim().toLowerCase();
    if (!OnlineStoreService.isValidSlug(slug)) {
      AppToast.show(context,
          message: 'La dirección debe tener de 3 a 40 letras sin tildes, números o guiones.', type: ToastType.warning);
      return;
    }
    final phone = _whatsapp?.replaceAll('+', '');
    if (phone == null || phone.isEmpty) {
      AppToast.show(context, message: 'Revisa el número de WhatsApp que recibe los pedidos.', type: ToastType.warning);
      return;
    }
    if (!_deliveryReady) {
      AppToast.show(context, message: 'Escribe cuánto cuesta el domicilio, o elige «Se acuerda por WhatsApp».', type: ToastType.warning);
      return;
    }
    if (_enabled && !await _canPublish()) return;
    if (!mounted) return;
    if (_cover == _coverOwn && _coverUrl == null) {
      AppToast.show(context, message: 'Sube tu foto de portada o elige otra opción.', type: ToastType.warning);
      return;
    }
    setState(() => _saving = true);
    try {
      final hadCover = _saved?.heroImageUrl != null;
      final saved = await _service.save(
        businessId: widget.business.id,
        slug: slug,
        enabled: _enabled,
        whatsapp: phone,
        welcome: _welcomeController.text,
        showStock: _showStock,
        heroPhotos: _template == StoreTemplate.fashion ? _cover == _coverProducts : _heroPhotos,
        heroImageUrl: _cover == _coverOwn ? _coverUrl : null,
        template: _template,
        heroTitle: _heroController.text.trim().isEmpty ? null : _heroController.text.trim(),
      );
      // Se quitó la foto propia: el archivo ya no se usa y se borra (regla de archivos sin uso)
      if (hadCover && saved.heroImageUrl == null) {
        await SupabaseService.instance.removeStorageFiles('product-images', widget.business.id, prefix: _coverFile);
        _coverUrl = null;
      }
      // Personalizar tienda (0.16.0): si la nube aún no lo tiene, lo demás queda guardado
      var lookSaved = true;
      try {
        _look = await _service.saveLook(businessId: widget.business.id, look: _lookToSave);
      } catch (e) {
        lookSaved = false;
        if (mounted) AppToast.show(context, message: '$e', type: ToastType.warning);
      }
      if (!mounted) return;
      setState(() {
        _saved = saved;
        _cleanSignature = _signature;
      });
      if (lookSaved) {
        AppToast.show(context,
            message: saved.enabled ? 'Tu tienda está publicada.' : 'Guardado. La tienda está apagada.',
            type: ToastType.success,
            above: _barHeight);
      }
    } catch (e) {
      if (mounted) AppToast.show(context, message: '$e', type: ToastType.error);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  /// La tienda publicada es Pro: sin plan, lo ofrece
  Future<bool> _canPublish() async {
    if (_pro) return true;
    final result = await ProUpsellSheet.show(
      context,
      business: widget.business,
      title: 'Tu tienda en línea',
      message: 'Publica tu catálogo con carrito en stockealo.online y recibe los pedidos por WhatsApp.',
      highlight: ProBenefit.onlineStore,
    );
    return result == ProUpsellResult.pro;
  }

  /// «Tienda encendida» se guarda al tocarlo (0.18.22). Manda lo que ya estaba guardado:
  /// los demás cambios de la pantalla siguen esperando «Guardar cambios».
  Future<void> _toggleStore(bool on) async {
    final now = _saved;
    if (now == null) return;
    if (on && !await _canPublish()) return;
    if (!mounted) return;
    setState(() {
      _enabled = on;
      _saving = true;
    });
    try {
      final saved = await _service.save(
        businessId: widget.business.id,
        slug: now.slug,
        enabled: on,
        whatsapp: now.whatsapp,
        welcome: now.welcome,
        showStock: now.showStock,
        heroPhotos: now.heroPhotos,
        heroImageUrl: now.heroImageUrl,
        template: now.template,
        heroTitle: now.heroTitle,
      );
      if (!mounted) return;
      setState(() => _saved = saved);
      AppToast.show(context,
          message: on ? 'Tu tienda está encendida.' : 'Tu tienda está apagada.', type: ToastType.success, above: _barHeight);
    } catch (e) {
      if (!mounted) return;
      setState(() => _enabled = !on);
      AppToast.show(context, message: '$e', type: ToastType.error, above: _barHeight);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  /// Alto de [_bottomBar], para que el aviso salga encima y no tape «Guardar cambios»
  static const _barHeight = 72.0;

  /// Nombre del archivo de la portada en la nube (uno por negocio: al cambiarla se reemplaza)
  static const _coverFile = 'store-cover';

  Future<void> _pickCover() async {
    final file = await ImagePicker().pickImage(source: ImageSource.gallery, maxWidth: 2000, imageQuality: 85);
    if (file == null || !mounted) return;
    setState(() => _uploadingCover = true);
    try {
      final url = await ProductImageService.instance.uploadBytes(
        businessId: widget.business.id,
        productId: _coverFile,
        bytes: await file.readAsBytes(),
        mimeType: file.mimeType,
      );
      if (mounted) {
        setState(() {
          _coverUrl = url;
          _cover = _coverOwn;
        });
        AppToast.show(context, message: 'Foto lista. Toca Guardar para publicarla.', type: ToastType.success);
      }
    } catch (e) {
      if (mounted) AppToast.show(context, message: '$e', type: ToastType.error);
    } finally {
      if (mounted) setState(() => _uploadingCover = false);
    }
  }

  /// Portada: fotos de productos (Moda), foto propia o sin foto
  Widget _coverPicker(StockealoColors c) {
    final fashion = _template == StoreTemplate.fashion;
    final options = {
      if (fashion) _coverProducts: 'Fotos de productos',
      _coverOwn: 'Mi propia foto',
      _coverNone: fashion ? 'Sin fotos' : 'Solo el color',
    };
    final value = options.containsKey(_cover) ? _cover : _coverNone;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SectionLabel('PORTADA', padding: EdgeInsets.only(top: AppSpace.md, bottom: AppSpace.sm)),
        FilterTabs<String>(
          wrap: true,
          options: options,
          value: value,
          onChanged: (v) => setState(() => _cover = v),
        ),
        const SizedBox(height: AppSpace.sm),
        Text(
          switch (value) {
            _coverProducts => 'Fotos pequeñas de tus productos junto al título.',
            _coverOwn => 'Tu logo en grande, un banner o una foto del local. Se ve ancha y baja, para que los productos queden a la vista.',
            _ => fashion ? 'Solo el título y el mensaje de bienvenida.' : 'La franja con el color de tu negocio y tu logo.',
          },
          style: AppText.caption(context),
        ),
        if (value == _coverOwn) ...[
          const SizedBox(height: AppSpace.sm),
          ClipRRect(
            borderRadius: BorderRadius.circular(AppRadius.control),
            child: AspectRatio(
              aspectRatio: 3,
              child: _coverUrl == null
                  ? ColoredBox(
                      color: c.surfaceMuted,
                      child: Center(child: Icon(Icons.image_outlined, color: c.inkFaint, size: 32)),
                    )
                  : Image.network(_coverUrl!, fit: BoxFit.cover,
                      errorBuilder: (_, __, ___) => ColoredBox(color: c.surfaceMuted)),
            ),
          ),
          const SizedBox(height: AppSpace.sm),
          OutlinedButton.icon(
            onPressed: _uploadingCover ? null : _pickCover,
            icon: _uploadingCover
                ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.upload_outlined, size: 18),
            label: Text(_coverUrl == null ? 'Subir foto' : 'Cambiar foto'),
          ),
        ],
      ],
    );
  }

  // ---------------------------------------------------------------------------
  // Personalizar tienda (0.16.0)
  // ---------------------------------------------------------------------------

  static IconData _templateIcon(String t) => switch (t) {
        StoreTemplate.fashion => Icons.checkroom_outlined,
        StoreTemplate.market => Icons.local_grocery_store_outlined,
        StoreTemplate.menu => Icons.restaurant_menu_outlined,
        StoreTemplate.boutique => Icons.diamond_outlined,
        _ => Icons.storefront_outlined,
      };

  /// Las 5 plantillas, de a dos por fila
  Widget _templatePicker(StockealoColors c) => LayoutBuilder(
        builder: (context, box) {
          final w = (box.maxWidth - AppSpace.sm) / 2;
          return Wrap(
            spacing: AppSpace.sm,
            runSpacing: AppSpace.sm,
            children: [
              for (final t in StoreTemplate.all)
                SizedBox(
                  width: box.maxWidth < 360 ? box.maxWidth : w,
                  child: Semantics(
                    button: true,
                    selected: _template == t,
                    child: Material(
                      color: c.surface,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(AppRadius.control + 2),
                        side: BorderSide(color: _template == t ? c.accent : c.line, width: _template == t ? 2 : 1),
                      ),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(AppRadius.control + 2),
                        onTap: () => setState(() => _template = t),
                        child: Padding(
                          padding: const EdgeInsets.all(AppSpace.md),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Icon(_templateIcon(t), size: 18, color: _template == t ? c.accent : c.inkMuted),
                                  const SizedBox(width: AppSpace.sm),
                                  Expanded(child: Text(StoreTemplate.label(t), style: AppText.body(context, weight: FontWeight.w700))),
                                  if (ProductTemplate.suggestedFor(widget.business.icon)?.storeTemplate == t)
                                    const StatusPill('Sugerida', tone: AppTone.accent, compact: true),
                                ],
                              ),
                              const SizedBox(height: AppSpace.xs),
                              Text(StoreTemplate.description(t), style: AppText.caption(context)),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          );
        },
      );

  /// Las 5 secciones (0.18.10, boceto aprobado). Cada una dice en una línea cómo
  /// está, sin abrirla.
  Widget _formCard(StockealoColors c) {
    final fashion = _template == StoreTemplate.fashion;
    final schedule = _look.schedule;
    final slug = _slugController.text.trim().toLowerCase();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _section(
          c,
          id: 'basics',
          number: 1,
          title: 'Lo básico',
          summary: [
            _saved == null ? 'Sin publicar' : (_enabled ? 'Encendida' : 'Apagada'),
            if (slug.isNotEmpty) 'tienda/$slug',
            _whatsapp == null ? 'falta el WhatsApp' : 'WhatsApp listo',
            if (_look.delivery) 'con domicilios',
            if (_paymentController.text.trim().isNotEmpty) 'datos de pago',
          ].join(' · '),
          children: _basics(c),
        ),
        _section(
          c,
          id: 'look',
          number: 2,
          title: 'Cómo se ve',
          summary: [
            StoreTemplate.label(_template),
            if (_heroController.text.trim().isNotEmpty) 'portada con título',
            fashion || _look.dark ? 'oscura' : 'clara',
            _look.accent == null ? 'color del negocio' : 'color propio',
          ].join(' · '),
          children: _looks(c, fashion),
        ),
        _section(
          c,
          id: 'products',
          number: 3,
          title: 'Productos',
          summary: [
            _look.featured.isEmpty
                ? 'sin destacados'
                : '${_look.featured.length} ${_look.featured.length == 1 ? 'destacado' : 'destacados'}',
            _showStock ? 'unidades visibles' : 'unidades ocultas',
            _look.adult ? 'con aviso +18' : 'sin aviso +18',
          ].join(' · '),
          children: _productsSection(c),
        ),
        _section(
          c,
          id: 'hours',
          number: 4,
          title: 'Horario y pedidos',
          summary: schedule?.text ?? 'Sin horario',
          children: [
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.schedule_outlined),
              title: Text('Horario', style: AppText.body(context)),
              subtitle: Text(
                schedule == null ? 'Muestra «Abierto» o «Cerrado». Fuera del horario los pedidos llegan con aviso.' : schedule.text,
                style: AppText.small(context),
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: _editSchedule,
            ),
            // Reservas en línea (0.18.15): confirmar solas, anticipación, límite y el tiempo
            // de «Lo decido en el local». Sin ningún horario se avisa: la tienda no ofrece horas.
            if (ProService.instance.status.value.services)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(_hasSchedule ? Icons.event_available_outlined : Icons.warning_amber_outlined,
                    color: _hasSchedule ? null : c.warning),
                title: Text('Reservas en línea', style: AppText.body(context)),
                subtitle: Text(
                  _bookingText(),
                  style: AppText.small(context, color: _hasSchedule ? null : c.warning),
                ),
                trailing: _savingBooking
                    ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.chevron_right),
                onTap: _savingBooking ? null : _editBooking,
              ),
          ],
        ),
        _section(
          c,
          id: 'instagram',
          number: 5,
          title: 'Instagram',
          summary: _hashtagsController.text.trim().isEmpty ? 'Sin hashtags propios' : _hashtagsController.text.trim(),
          last: true,
          children: [
            TextField(
              controller: _hashtagsController,
              maxLines: 2,
              minLines: 1,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                labelText: 'Tus hashtags (opcional)',
                hintText: '${StoreLook.nameHashtag(widget.business.name) ?? '#MiNegocio'} #Domicilios',
                helperText: 'Salen en el texto de Instagram, junto a los sugeridos para tu tipo de negocio.',
                helperMaxLines: 2,
              ),
            ),
          ],
        ),
      ],
    );
  }

  /// Una sección: número, título, resumen de una línea y lo de adentro al abrirla
  Widget _section(StockealoColors c,
      {required String id,
      required int number,
      required String title,
      required String summary,
      required List<Widget> children,
      bool last = false}) {
    final open = _open.contains(id);
    return Container(
      margin: EdgeInsets.only(bottom: last ? 0 : AppSpace.sm),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(AppRadius.card),
        border: Border.all(color: c.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            button: true,
            expanded: open,
            child: InkWell(
              borderRadius: BorderRadius.circular(AppRadius.card),
              onTap: () => setState(() => open ? _open.remove(id) : _open.add(id)),
              child: Padding(
                padding: const EdgeInsets.all(AppSpace.md),
                child: Row(
                  children: [
                    Container(
                      width: 32,
                      height: 32,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: open ? c.accent : c.surfaceMuted,
                        borderRadius: BorderRadius.circular(AppRadius.tile),
                      ),
                      child: Text('$number',
                          style: AppText.body(context, weight: FontWeight.w800, color: open ? c.onAccent : c.inkMuted)),
                    ),
                    const SizedBox(width: AppSpace.md),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(title, style: AppText.body(context, weight: FontWeight.w700)),
                          if (!open)
                            Text(summary,
                                maxLines: 1, overflow: TextOverflow.ellipsis, style: AppText.small(context, color: c.inkMuted)),
                        ],
                      ),
                    ),
                    Icon(open ? Icons.expand_less : Icons.expand_more, color: c.inkMuted),
                  ],
                ),
              ),
            ),
          ),
          if (open)
            Padding(
              padding: const EdgeInsets.fromLTRB(AppSpace.md, 0, AppSpace.md, AppSpace.md),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children),
            ),
        ],
      ),
    );
  }

  /// 1. Lo básico: encendida, dirección de la tienda, WhatsApp, dirección del local
  /// con su mapa y datos de pago
  List<Widget> _basics(StockealoColors c) {
    final address = _address;
    return [
      // Sin guardar nunca, no hay nada encendido (0.18.1): «Publicar mi tienda» la enciende
      if (_saved == null)
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: Icon(Icons.storefront_outlined, color: c.inkMuted),
          title: Text('Tu tienda todavía no está publicada', style: AppText.body(context, weight: FontWeight.w600)),
          subtitle: Text('Elige la dirección y toca «Publicar mi tienda» abajo.', style: AppText.small(context, color: c.inkMuted)),
        )
      else
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text('Tienda encendida', style: AppText.body(context, weight: FontWeight.w600)),
          subtitle: Text('Apágala cuando no quieras recibir pedidos', style: AppText.small(context, color: c.inkMuted)),
          value: _enabled,
          onChanged: _saving ? null : _toggleStore,
        ),
      const SizedBox(height: AppSpace.sm),
      TextField(
        controller: _slugController,
        autocorrect: false,
        onChanged: (_) => setState(() {}),
        decoration: InputDecoration(
          labelText: 'Dirección de tu tienda',
          prefixText: 'tienda/',
          helperText: '$storeBaseUrl/${_slugController.text.trim().toLowerCase()}',
          helperMaxLines: 2,
        ),
      ),
      const SizedBox(height: AppSpace.md),
      PhoneField(
        initialValue: _initialWhatsapp,
        defaultCountry: countryByCode(widget.business.country),
        label: 'WhatsApp de pedidos',
        required: true,
        onChanged: (v) => setState(() => _whatsapp = v.isValid ? v.e164 : null),
      ),
      const SizedBox(height: AppSpace.sm),
      // La dirección del local (0.16.9): la de «Datos del recibo», sin escribirla dos veces
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: Text('Mostrar la dirección del local', style: AppText.body(context)),
        subtitle: Text(
          address == null ? 'Sale en la tienda y al reservar, con «Cómo llegar».' : '$address. Sale en la tienda y al reservar.',
          style: AppText.small(context),
        ),
        value: _look.address,
        onChanged: (v) => setState(() => _look = _look.copyWith(address: v)),
      ),
      // 0.18.10: si falta, se escribe aquí mismo (se guarda en «Datos del recibo»)
      if (_look.address && address == null) ...[
        Text('Todavía no tienes dirección. Escríbela aquí:', style: AppText.small(context, color: c.warning)),
        const SizedBox(height: AppSpace.xs),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: TextField(
                controller: _addressController,
                textCapitalization: TextCapitalization.sentences,
                decoration: const InputDecoration(
                  labelText: 'Dirección del local',
                  hintText: 'Ej.: Cra. 7 # 12-34, Centro, Bogotá',
                  helperText: 'Es la misma de «Datos del recibo»: se guarda una sola vez.',
                  helperMaxLines: 2,
                ),
                onSubmitted: (_) => _saveAddress(),
              ),
            ),
            const SizedBox(width: AppSpace.sm),
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: OutlinedButton(
                onPressed: _savingAddress ? null : _saveAddress,
                child: Text(_savingAddress ? 'Guardando…' : 'Guardar'),
              ),
            ),
          ],
        ),
      ],
      // El mapa (OpenStreetMap, gratis): el pin se mueve tocando el mapa
      if (_look.address && address != null) ...[
        const SizedBox(height: AppSpace.sm),
        Text('Ubicación en el mapa', style: AppText.body(context, weight: FontWeight.w600)),
        const SizedBox(height: AppSpace.xs),
        if (_look.hasLocation) ...[
          StoreMap(
            lat: _look.lat!,
            lng: _look.lng!,
            height: 170,
            interactive: true,
            onMoved: (p) => setState(() => _look = _look.copyWith(lat: p.latitude, lng: p.longitude)),
          ),
          const SizedBox(height: AppSpace.xs),
          Text('Toca el mapa donde está tu local para mover el pin.', style: AppText.caption(context, color: c.inkMuted)),
        ] else
          Text('Ubica tu local para que en la tienda salga el mapa con «Cómo llegar».',
              style: AppText.small(context, color: c.inkMuted)),
        const SizedBox(height: AppSpace.sm),
        Wrap(
          spacing: AppSpace.sm,
          runSpacing: AppSpace.sm,
          children: [
            OutlinedButton.icon(
              onPressed: _locating ? null : _findOnMap,
              icon: const Icon(Icons.search, size: 18),
              label: Text(_locating ? 'Buscando…' : 'Buscar en el mapa'),
            ),
            if (StoreMap.canUseDeviceLocation)
              OutlinedButton.icon(
                onPressed: _locating ? null : _useMyLocation,
                icon: const Icon(Icons.my_location, size: 18),
                label: const Text('Usar mi ubicación'),
              ),
            if (_look.hasLocation)
              TextButton(
                onPressed: () => setState(() => _look = _look.copyWith(clearLocation: true)),
                child: const Text('Quitar el mapa'),
              ),
          ],
        ),
      ],
      const SizedBox(height: AppSpace.md),
      TextField(
        controller: _paymentController,
        maxLength: 300,
        maxLines: 3,
        minLines: 1,
        textCapitalization: TextCapitalization.sentences,
        onChanged: (_) => setState(() {}),
        decoration: const InputDecoration(
          labelText: 'Datos de pago (opcional)',
          hintText: 'Ej.: Nequi 300 123 4567 a nombre de Rosa',
          helperText: 'Salen al final del pedido, para que el cliente sepa cómo pagarte.',
        ),
      ),
      const SizedBox(height: AppSpace.sm),
      ..._deliveries(c),
    ];
  }

  /// Domicilios (0.18.22): apagado, la tienda es solo para recoger en el local
  List<Widget> _deliveries(StockealoColors c) => [
        SwitchListTile(
          key: const ValueKey('store-delivery'),
          contentPadding: EdgeInsets.zero,
          title: Text('Hago domicilios', style: AppText.body(context, weight: FontWeight.w600)),
          subtitle: Text(
            _look.delivery ? 'El cliente elige recoger o domicilio' : 'Apagado: solo recoger en el local',
            style: AppText.small(context, color: c.inkMuted),
          ),
          value: _look.delivery,
          onChanged: (v) => setState(() => _look = _look.copyWith(delivery: v)),
        ),
        if (_look.delivery) ...[
          const SizedBox(height: AppSpace.xs),
          Text('¿Cuánto cuesta?', style: AppText.body(context, weight: FontWeight.w600)),
          const SizedBox(height: AppSpace.sm),
          ChoiceBoxes<bool>(
            options: const [
              (value: true, label: 'Precio fijo', detail: null),
              (value: false, label: 'Se acuerda por WhatsApp', detail: null),
            ],
            value: _fixedDeliveryFee,
            onChanged: (v) => setState(() => _fixedDeliveryFee = v),
          ),
          if (_fixedDeliveryFee) ...[
            const SizedBox(height: AppSpace.md),
            TextField(
              key: const ValueKey('store-delivery-fee'),
              controller: _deliveryFeeController,
              keyboardType: TextInputType.number,
              inputFormatters: MoneyInput.formatters,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                labelText: 'Costo del domicilio',
                prefixText: '\$ ',
                helperText: _deliveryFeeController.text.isEmpty ? 'Escribe cuánto cobras. Con 0 sale gratis.' : null,
              ),
            ),
          ],
          const SizedBox(height: AppSpace.md),
          TextField(
            controller: _deliveryNoteController,
            maxLength: StoreLook.maxDeliveryNote,
            textCapitalization: TextCapitalization.sentences,
            onChanged: (_) => setState(() {}),
            decoration: const InputDecoration(labelText: 'Nota para el cliente (opcional)', hintText: 'Ej.: Solo en el barrio'),
          ),
          Text('El costo es del domiciliario: no suma en tus ventas ni en tu ganancia.',
              style: AppText.small(context, color: c.inkMuted)),
        ],
      ];

  /// Con «Precio fijo» hay que escribir cuánto cuesta el domicilio
  bool get _deliveryReady => !_look.delivery || !_fixedDeliveryFee || _deliveryFeeController.text.isNotEmpty;

  /// 2. Cómo se ve: plantilla, portada, bienvenida, color, modo oscuro e íconos
  List<Widget> _looks(StockealoColors c, bool fashion) => [
        // Cómo se ve la tienda: Clásica, Moda, Mercado, Menú o Boutique (0.16.0)
        const SectionLabel('PLANTILLA', padding: EdgeInsets.only(bottom: AppSpace.sm)),
        _templatePicker(c),
        if (fashion) ...[
          const SizedBox(height: AppSpace.md),
          TextField(
            controller: _heroController,
            maxLength: 80,
            textCapitalization: TextCapitalization.sentences,
            onChanged: (_) => setState(() {}),
            decoration: const InputDecoration(
              labelText: 'Título de la portada (opcional)',
              hintText: 'Ej.: Chaquetas y abrigos para el frío',
            ),
          ),
        ],
        const SizedBox(height: AppSpace.md),
        TextField(
          controller: _welcomeController,
          onChanged: (_) => setState(() {}),
          maxLength: 280,
          maxLines: 3,
          minLines: 1,
          textCapitalization: TextCapitalization.sentences,
          decoration: const InputDecoration(
            labelText: 'Mensaje de bienvenida (opcional)',
            hintText: 'Ej.: Domicilios gratis en el barrio',
          ),
        ),
        _coverPicker(c),
        const SizedBox(height: AppSpace.md),
        const SectionLabel('COLOR Y ESTILO', padding: EdgeInsets.only(bottom: AppSpace.sm)),
        Wrap(
          spacing: AppSpace.sm,
          runSpacing: AppSpace.sm,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            ChoiceChip(
              label: const Text('El del negocio'),
              selected: _look.accent == null,
              onSelected: (_) => setState(() => _look = _look.copyWith(clearAccent: true)),
            ),
            for (final e in AppPalette.businessColors.entries)
              Tooltip(
                message: e.key,
                child: InkResponse(
                  onTap: () => setState(() => _look = _look.copyWith(accent: AppPalette.toHex(e.value))),
                  radius: 22,
                  child: Container(
                    width: 32,
                    height: 32,
                    decoration: BoxDecoration(
                      color: e.value,
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: _look.accent == AppPalette.toHex(e.value) ? c.ink : c.line,
                        width: _look.accent == AppPalette.toHex(e.value) ? 3 : 1,
                      ),
                    ),
                    child: _look.accent == AppPalette.toHex(e.value) ? Icon(Icons.check, size: 18, color: c.onAccent) : null,
                  ),
                ),
              ),
          ],
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text('Modo oscuro', style: AppText.body(context)),
          subtitle: Text(fashion ? 'Moda siempre es oscura.' : 'Fondo oscuro con tu color.', style: AppText.small(context)),
          value: fashion || _look.dark,
          onChanged: fashion ? null : (v) => setState(() => _look = _look.copyWith(dark: v)),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text('Mostrar íconos de categoría', style: AppText.body(context)),
          subtitle: Text('Cada categoría con su dibujo. Apagado: solo el nombre. Se cambian en Productos › Categorías.',
              style: AppText.small(context)),
          value: _look.icons,
          onChanged: (v) => setState(() => _look = _look.copyWith(icons: v)),
        ),
      ];

  /// 3. Productos: destacados, unidades disponibles y aviso +18
  List<Widget> _productsSection(StockealoColors c) => [
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.star_outline),
          title: Text('Destacados', style: AppText.body(context)),
          subtitle: Text(
            _look.featured.isEmpty
                ? 'Hasta ${StoreLook.maxFeatured} productos que salen primero'
                : '${_look.featured.length} ${_look.featured.length == 1 ? 'elegido' : 'elegidos'}: salen primero',
            style: AppText.small(context),
          ),
          trailing: const Icon(Icons.chevron_right),
          onTap: _pickFeatured,
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text('Mostrar unidades disponibles', style: AppText.body(context)),
          subtitle: Text(
            'Si lo apagas, la tienda solo avisa «Quedan pocas, pide pronto» cuando quedan 3 o menos.',
            style: AppText.small(context),
          ),
          value: _showStock,
          onChanged: (v) => setState(() => _showStock = v),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text('Aviso +18', style: AppText.body(context)),
          subtitle: Text('Al entrar pregunta «¿Tienes 18 años o más?». Para licores y vapers.', style: AppText.small(context)),
          value: _look.adult,
          onChanged: (v) => setState(() => _look = _look.copyWith(adult: v)),
        ),
      ];

  /// Las reservas usan el horario del negocio de Servicios (o el propio de cada empleado)
  /// Resumen de las reservas; las horas salen del horario de cada empleado (o del negocio)
  String _bookingText() {
    if (_saved == null) return 'Publica tu tienda para recibir citas.';
    if (!_hasSchedule) {
      return 'Sin horario: pon el del negocio o el de tus empleados en Servicios › Empleados para que la tienda ofrezca horas.';
    }
    return '${(_booking ?? const BookingRules()).summary}. Las horas salen del horario de cada empleado.';
  }

  /// Barra fija de abajo (0.18.10): «Vista previa» y «Guardar cambios», siempre a la vista
  Widget _bottomBar(StockealoColors c) => Container(
        decoration: BoxDecoration(color: c.surface, border: Border(top: BorderSide(color: c.line))),
        // En el celular, a la derecha queda el espacio del muñequito de Stocky (0.18.14)
        padding: EdgeInsets.fromLTRB(AppSpace.lg, AppSpace.sm, AppSpace.lg + (MediaQuery.sizeOf(context).width < 520 ? 72 : 0),
            AppSpace.sm + MediaQuery.paddingOf(context).bottom),
        // heightFactor 1 (0.18.14): sin esto el Center toma todo el alto y tapa la pantalla
        child: Center(
          heightFactor: 1,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: ContentWidth.max),
            // En el celular «Vista previa» es solo el ícono: con texto quedaba aplastado
            // en tres renglones (0.18.14)
            child: Row(
              children: [
                if (MediaQuery.sizeOf(context).width < 520)
                  IconButton.outlined(
                    tooltip: 'Vista previa',
                    onPressed: _preview,
                    icon: const Icon(Icons.visibility_outlined),
                  )
                else
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: _preview,
                      icon: const Icon(Icons.visibility_outlined, size: 18),
                      label: const Text('Vista previa'),
                    ),
                  ),
                const SizedBox(width: AppSpace.sm),
                Expanded(
                  flex: 3,
                  child: PrimaryActionButton(
                    label: _saving ? 'Guardando…' : (_saved == null ? 'Publicar mi tienda' : 'Guardar cambios'),
                    icon: Icons.storefront_outlined,
                    onPressed: _saving ? null : _save,
                  ),
                ),
              ],
            ),
          ),
        ),
      );

  /// Lo que se ve en la vista previa, para saber si hay cambios sin guardar
  String get _signature {
    final l = _lookToSave;
    return [
      _template, _heroController.text.trim(), _welcomeController.text.trim(), _cover, _coverUrl, _heroPhotos,
      l.accent, l.dark, l.featured.join(','), l.payment, l.adult, l.hashtags.join(','), l.lat, l.lng, l.icons, l.address,
      l.delivery, l.deliveryFee, l.deliveryNote,
    ].join('|');
  }

  /// Cómo estaba al cargar o al guardar por última vez
  String? _cleanSignature;

  StoreLook get _lookToSave {
    final pay = _paymentController.text.trim();
    final note = _deliveryNoteController.text.trim();
    final look = _look.copyWith(
      hashtags: StoreLook.parseHashtags(_hashtagsController.text),
      deliveryTerms: (
        fee: _fixedDeliveryFee && _deliveryFeeController.text.isNotEmpty ? MoneyInput.parse(_deliveryFeeController.text) : null,
        note: note.isEmpty ? null : note,
      ),
    );
    return pay.isEmpty ? look.copyWith(clearPayment: true) : look.copyWith(payment: pay);
  }

  Future<void> _pickFeatured() async {
    final products = (await ProductRepository.instance.getAllProducts(widget.business.id)).sellable.where((p) => p.stock > 0).toList()
      ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    if (!mounted) return;
    final picked = [..._look.featured];
    var query = '';
    final ok = await AppSheet.show<bool>(
      context: context,
      title: 'Destacados',
      subtitle: 'Elige hasta ${StoreLook.maxFeatured}. Salen primero, en el orden en que los eliges.',
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) {
          final shown = products.where((p) => query.isEmpty || p.name.toLowerCase().contains(query)).take(60).toList();
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                decoration: const InputDecoration(hintText: 'Buscar producto', prefixIcon: Icon(Icons.search_outlined)),
                onChanged: (v) => setLocal(() => query = v.trim().toLowerCase()),
              ),
              const SizedBox(height: AppSpace.sm),
              if (products.isEmpty)
                Padding(
                  padding: const EdgeInsets.all(AppSpace.lg),
                  child: Text('No tienes productos con stock.', textAlign: TextAlign.center, style: AppText.body(ctx)),
                ),
              for (final p in shown)
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  value: picked.contains(p.id),
                  title: Text(p.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                  subtitle: picked.contains(p.id) ? Text('N.º ${picked.indexOf(p.id) + 1}') : null,
                  onChanged: (v) => setLocal(() {
                    if (v == true) {
                      if (picked.length >= StoreLook.maxFeatured) {
                        AppToast.show(ctx, message: 'Máximo ${StoreLook.maxFeatured} destacados.', type: ToastType.warning);
                        return;
                      }
                      picked.add(p.id);
                    } else {
                      picked.remove(p.id);
                    }
                  }),
                ),
              const SizedBox(height: AppSpace.md),
              FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text('Listo · ${picked.length} de ${StoreLook.maxFeatured}')),
            ],
          );
        },
      ),
    );
    if (ok == true && mounted) setState(() => _look = _look.copyWith(featured: picked));
  }

  Future<void> _editSchedule() async {
    final current = _look.schedule;
    final days = {...?current?.days};
    if (days.isEmpty) days.addAll([1, 2, 3, 4, 5, 6]);
    var open = current?.open ?? '07:00';
    var close = current?.close ?? '20:00';
    TimeOfDay time(String hhmm) => TimeOfDay(hour: int.parse(hhmm.split(':')[0]), minute: int.parse(hhmm.split(':')[1]));
    String hhmm(TimeOfDay t) => '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
    final result = await AppSheet.show<String>(
      context: context,
      title: 'Horario de la tienda',
      subtitle: 'Fuera del horario la tienda dice «Cerrado», pero los pedidos llegan igual con aviso.',
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('Días', style: AppText.body(ctx, weight: FontWeight.w600)),
            const SizedBox(height: AppSpace.sm),
            Wrap(
              spacing: AppSpace.xs + 2,
              runSpacing: AppSpace.xs + 2,
              children: [
                for (var d = 1; d <= 7; d++)
                  FilterChip(
                    label: Text(StoreSchedule.dayShort[d - 1]),
                    tooltip: const ['Lunes', 'Martes', 'Miércoles', 'Jueves', 'Viernes', 'Sábado', 'Domingo'][d - 1],
                    selected: days.contains(d),
                    showCheckmark: false,
                    onSelected: (v) => setLocal(() => v ? days.add(d) : days.remove(d)),
                  ),
              ],
            ),
            const SizedBox(height: AppSpace.md),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    icon: const Icon(Icons.wb_sunny_outlined, size: 18),
                    label: Text('Abre ${StoreSchedule.hourText(open)}'),
                    onPressed: () async {
                      final t = await showAppTimePicker(ctx, initialTime: time(open), helpText: 'Hora de abrir');
                      if (t != null) setLocal(() => open = hhmm(t));
                    },
                  ),
                ),
                const SizedBox(width: AppSpace.sm),
                Expanded(
                  child: OutlinedButton.icon(
                    icon: const Icon(Icons.nightlight_outlined, size: 18),
                    label: Text('Cierra ${StoreSchedule.hourText(close)}'),
                    onPressed: () async {
                      final t = await showAppTimePicker(ctx, initialTime: time(close), helpText: 'Hora de cerrar');
                      if (t != null) setLocal(() => close = hhmm(t));
                    },
                  ),
                ),
              ],
            ),
            const SizedBox(height: AppSpace.lg),
            FilledButton(onPressed: days.isEmpty ? null : () => Navigator.pop(ctx, 'ok'), child: const Text('Listo')),
            if (current != null)
              TextButton(onPressed: () => Navigator.pop(ctx, 'clear'), child: const Text('Quitar el horario')),
          ],
        ),
      ),
    );
    if (!mounted || result == null) return;
    setState(() => _look = result == 'clear'
        ? _look.copyWith(clearSchedule: true)
        : _look.copyWith(schedule: StoreSchedule(days: days, open: open, close: close)));
  }

  /// Cómo queda, con lo que está en pantalla y sin guardar: la tienda publicada con el
  /// diseño nuevo, o (si aún no está publicada) con los productos de este celular
  Future<void> _preview() async {
    final slug = _slugController.text.trim().toLowerCase();
    PublicStore? base;
    try {
      if (_saved?.enabled == true) base = await _service.getPublic(_saved!.slug);
    } catch (_) {}
    base ??= await _localStore(slug);
    if (!mounted) return;
    final unsaved = _signature != _cleanSignature;
    final store = base.copyWith(
      template: _template,
      heroTitle: _heroController.text.trim().isEmpty ? null : _heroController.text.trim(),
      heroPhotos: _template == StoreTemplate.fashion ? _cover == _coverProducts : _heroPhotos,
      heroImageUrl: _cover == _coverOwn ? _coverUrl : null,
      welcome: _welcomeController.text.trim(),
      look: _lookToSave,
    );
    await AppPane.push(
      context,
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => Scaffold(
          // «Sin guardar» solo si de verdad cambió algo (0.16.7, hallazgo 40)
          appBar: AppBar(title: const Text('Vista previa'), actions: [
            if (_saved == null)
              const Padding(padding: EdgeInsets.only(right: AppSpace.md), child: StatusPill('Sin publicar', tone: AppTone.warning))
            else if (unsaved)
              const Padding(padding: EdgeInsets.only(right: AppSpace.md), child: StatusPill('Sin guardar', tone: AppTone.warning)),
          ]),
          body: StorePage(
            slug: store.slug,
            loader: (_) async => store,
            maintenanceLoader: () async => MaintenanceState.none,
            bookingPreview: _saved?.enabled == true,
          ),
        ),
      ),
    );
  }

  /// La dirección del local: la escrita aquí o la de «Datos del recibo»
  String? get _address => _addressOverride ?? TicketInfo.of(widget.business).address;

  /// Guarda la dirección en «Datos del recibo» (0.18.10): se escribe aquí mismo si
  /// faltaba, sin ir a Ajustes, y sigue siendo una sola
  Future<void> _saveAddress() async {
    final text = _addressController.text.trim();
    if (text.isEmpty) return;
    FocusScope.of(context).unfocus();
    setState(() => _savingAddress = true);
    final now = TicketInfo.of(widget.business);
    final next = TicketInfo(taxId: now.taxId, address: text, phone: now.phone, footer: now.footer);
    final saved = await BusinessRepository.instance.updateBusiness(id: widget.business.id, ticketInfo: next.encode() ?? '');
    if (!mounted) return;
    setState(() {
      _savingAddress = false;
      if (saved != null) _addressOverride = text;
    });
    if (saved == null) {
      AppToast.showError(context, 'No se pudo guardar la dirección.');
      return;
    }
    AppToast.showSuccess(context, 'Dirección guardada. También sale en tus recibos.');
    if (!_look.hasLocation) await _findOnMap();
  }

  /// «Buscar en el mapa»: ubica la dirección escrita (OpenStreetMap)
  Future<void> _findOnMap() async {
    final address = _address;
    if (address == null) return;
    setState(() => _locating = true);
    final city = widget.business.country;
    final point = await StoreMap.search(address, countryCode: city);
    if (!mounted) return;
    setState(() {
      _locating = false;
      if (point != null) _look = _look.copyWith(lat: point.latitude, lng: point.longitude);
    });
    if (point == null) {
      AppToast.show(context,
          message: 'No encontramos esa dirección en el mapa. Toca el mapa donde está tu local.', type: ToastType.info);
    }
  }

  /// «Usar mi ubicación» (solo en la web: el navegador pide el permiso)
  Future<void> _useMyLocation() async {
    setState(() => _locating = true);
    final point = await StoreMap.deviceLocation();
    if (!mounted) return;
    setState(() {
      _locating = false;
      if (point != null) _look = _look.copyWith(lat: point.latitude, lng: point.longitude);
    });
    if (point == null) AppToast.show(context, message: 'No se pudo leer tu ubicación.', type: ToastType.info);
  }

  Future<PublicStore> _localStore(String slug) async {
    final products = (await ProductRepository.instance.getAllProducts(widget.business.id)).sellable.toList();
    final categories = await ProductRepository.instance.getCategories(widget.business.id);
    return PublicStore(
      address: _address,
      timeZone: widget.business.zone,
      // Los íconos de las categorías, como los trae la tienda publicada (0.16.8)
      categoryIcons: {
        for (final c in categories)
          if ((c.icon ?? '').isNotEmpty) c.name.trim().toLowerCase(): c.icon!,
      },
      slug: slug.isEmpty ? 'mi-tienda' : slug,
      whatsapp: _whatsapp?.replaceAll('+', '') ?? '',
      businessName: widget.business.name,
      currency: widget.business.currency,
      color: widget.business.color,
      logoUrl: (widget.business.logoUrl ?? '').startsWith('https://') ? widget.business.logoUrl : null,
      products: [
        for (final p in products)
          if (p.stock > 0 && p.salePrice > 0)
            StoreProduct(
              id: p.id,
              name: p.name,
              category: p.category.trim(),
              price: p.salePrice,
              description: (p.description ?? '').trim().isEmpty ? null : p.description!.trim(),
              imageUrl: (p.photoPath ?? '').startsWith('https://') ? p.photoPath : null,
              oldPrice: (p.comparePrice ?? 0) > p.salePrice ? p.comparePrice : null,
              few: p.stock <= 3,
              priceTiers: p.priceTiers,
            ),
      ],
    );
  }

  Future<void> _copyLink(String url) async {
    await AppClipboard.copy(context, url, message: 'Enlace copiado');
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Scaffold(
      backgroundColor: c.paper,
      appBar: widget.embedded ? null : AppBar(title: const Text('Tienda en línea')),
      bottomNavigationBar: _loading || _loadError != null ? null : _bottomBar(c),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _loadError != null
              ? _errorView(c)
              : LayoutBuilder(builder: (context, box) {
                  final options = _options(c);
                  // Computador ancho (0.18.10): las opciones a la izquierda y la tienda al lado
                  if (box.maxWidth < _previewFrom) return options;
                  return Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(child: options),
                      SizedBox(width: _previewWidth + AppSpace.lg * 2, child: _sidePreview(c)),
                    ],
                  );
                }),
    );
  }

  /// Desde este ancho la vista previa va al lado de las opciones
  static const _previewFrom = 1100.0;
  static const _previewWidth = 380.0;

  /// La tienda sin los cambios (publicada o armada con los productos), para la
  /// vista previa del lado. Se arma una vez; los cambios se le ponen encima.
  Future<PublicStore>? _previewBase;

  Future<PublicStore> _loadPreviewBase() async {
    PublicStore? base;
    try {
      if (_saved?.enabled == true) base = await _service.getPublic(_saved!.slug);
    } catch (_) {}
    return base ?? await _localStore(_slugController.text.trim().toLowerCase());
  }

  /// Lo que se está editando, sobre la tienda de base
  PublicStore _withChanges(PublicStore base) => base.copyWith(
        template: _template,
        heroTitle: _heroController.text.trim().isEmpty ? null : _heroController.text.trim(),
        heroPhotos: _template == StoreTemplate.fashion ? _cover == _coverProducts : _heroPhotos,
        heroImageUrl: _cover == _coverOwn ? _coverUrl : null,
        welcome: _welcomeController.text.trim(),
        look: _lookToSave,
      );

  Widget _sidePreview(StockealoColors c) {
    _previewBase ??= _loadPreviewBase();
    return Padding(
      padding: const EdgeInsets.fromLTRB(AppSpace.lg, AppSpace.sm, AppSpace.lg, AppSpace.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(child: Text('Vista previa', style: AppText.body(context, weight: FontWeight.w700))),
              Text('Cambia mientras editas', style: AppText.caption(context, color: c.inkMuted)),
            ],
          ),
          const SizedBox(height: AppSpace.sm),
          Expanded(
            child: Container(
              decoration: BoxDecoration(
                color: c.ink,
                borderRadius: BorderRadius.circular(32),
              ),
              padding: const EdgeInsets.all(10),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(24),
                child: FutureBuilder<PublicStore>(
                  future: _previewBase,
                  builder: (context, snap) {
                    final base = snap.data;
                    if (base == null) return Container(color: c.paper, child: const Center(child: CircularProgressIndicator()));
                    final store = _withChanges(base);
                    // La tienda se arma con el ancho de la pantalla; aquí debe creer que mide
                    // lo que mide el recuadro, si no arma la cabecera del computador (0.18.14)
                    return LayoutBuilder(
                      builder: (context, box) => MediaQuery(
                        data: MediaQuery.of(context).copyWith(size: box.biggest),
                        child: StorePage(
                          // Se vuelve a armar cuando cambia algo de lo que se ve
                          key: ValueKey(_signature),
                          slug: store.slug,
                          loader: (_) async => store,
                          maintenanceLoader: () async => MaintenanceState.none,
                          bookingPreview: _saved?.enabled == true,
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// Las opciones de la tienda (las 5 secciones y lo de arriba)
  Widget _options(StockealoColors c) => ContentListView(
                  // Abajo, espacio para que «Publicar mi tienda» suba por encima de Stocky
                  padding: const EdgeInsets.fromLTRB(AppSpace.lg, AppSpace.sm, AppSpace.lg, StockyFloatingButton.clearance),
                  children: [
                    if (_saved != null && _saved!.enabled && _pro) ...[
                      _liveCard(c, _saved!),
                      const SizedBox(height: AppSpace.md),
                    ] else ...[
                      _introCard(c),
                      const SizedBox(height: AppSpace.md),
                    ],
                    if (!_cloudSync) ...[
                      _cloudCard(c),
                      const SizedBox(height: AppSpace.md),
                    ],
                    _formCard(c),
                  ],
                );

  Widget _errorView(StockealoColors c) => Center(
        child: Padding(
          padding: const EdgeInsets.all(AppSpace.xl),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(_loadError!, textAlign: TextAlign.center, style: AppText.body(context, color: c.inkMuted)),
              const SizedBox(height: AppSpace.md),
              OutlinedButton(onPressed: _load, child: const Text('Reintentar')),
            ],
          ),
        ),
      );

  Widget _card(StockealoColors c, {required Widget child, Color? color}) => AppCard(color: color, child: child);

  Widget _introCard(StockealoColors c) => _card(
        c,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.storefront_outlined, color: c.accent, size: 28),
            const SizedBox(width: AppSpace.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text('Tu catálogo con carrito', style: AppText.title(context)),
                      ),
                      if (!_pro) ...[const SizedBox(width: AppSpace.sm), const ProCrown()],
                    ],
                  ),
                  const SizedBox(height: AppSpace.xs),
                  Text(
                    'Tus clientes ven los productos con stock, eligen y te mandan el pedido por WhatsApp. '
                    'No muestra costos ni datos de tus clientes.',
                    style: AppText.small(context, color: c.inkMuted),
                  ),
                ],
              ),
            ),
          ],
        ),
      );

  /// La tienda publicada (diseño nuevo, 0.15.0): el enlace, su estado y qué hacer
  Widget _liveCard(StockealoColors c, OnlineStoreConfig store) => AppCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(color: c.successSoft, borderRadius: BorderRadius.circular(AppRadius.tile)),
                  child: Icon(Icons.storefront_outlined, color: c.success),
                ),
                const SizedBox(width: AppSpace.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Tu tienda', style: AppText.title(context)),
                      const SizedBox(height: 2),
                      SelectableText(store.url, maxLines: 1, style: AppText.small(context, weight: FontWeight.w600, color: c.accent)),
                    ],
                  ),
                ),
                const SizedBox(width: AppSpace.sm),
                const StatusPill('Publicada', tone: AppTone.success, dot: true),
              ],
            ),
            // Una tienda vieja pudo quedar publicada sin número (0.16.8, #39)
            if (store.whatsapp.trim().isEmpty) ...[
              const SizedBox(height: AppSpace.sm),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.warning_amber_outlined, size: 18, color: c.warning),
                  const SizedBox(width: AppSpace.xs),
                  Expanded(
                    child: Text('Sin WhatsApp no te llegan los pedidos. Escribe el número abajo y guarda.',
                        style: AppText.small(context, weight: FontWeight.w600, color: c.warning)),
                  ),
                ],
              ),
            ],
            const SizedBox(height: AppSpace.md),
            Wrap(
              spacing: AppSpace.sm,
              runSpacing: AppSpace.sm,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                FilledButton.icon(
                  onPressed: () => launchUrl(Uri.parse(store.url), mode: LaunchMode.externalApplication),
                  icon: const Icon(Icons.open_in_new_outlined, size: 18),
                  label: const Text('Ver mi tienda'),
                ),
                OutlinedButton.icon(
                  onPressed: () => Share.share('Mira mi tienda y haz tu pedido aquí: ${store.url}',
                      subject: widget.business.name),
                  icon: const Icon(Icons.share_outlined, size: 18),
                  label: const Text('Compartir'),
                ),
                IconButton.outlined(
                  tooltip: 'Copiar el enlace',
                  onPressed: () => _copyLink(store.url),
                  icon: const Icon(Icons.copy_outlined, size: 18),
                ),
                // Estadísticas (0.16.0, fase 4)
                OutlinedButton.icon(
                  onPressed: () => StoreStatsScreen.open(context, widget.business),
                  icon: const Icon(Icons.insights_outlined, size: 18),
                  label: const Text('Estadísticas'),
                ),
                // Cupones de la tienda (0.16.0, fase 7)
                OutlinedButton.icon(
                  onPressed: () => StoreCouponsScreen.open(context, widget.business, store.url),
                  icon: const Icon(Icons.local_offer_outlined, size: 18),
                  label: const Text('Cupones'),
                ),
                // QR para el mostrador (0.16.0, fase 3)
                OutlinedButton.icon(
                  onPressed: () => StoreQrSheet.show(context, business: widget.business, store: store),
                  icon: const Icon(Icons.qr_code_2_outlined, size: 18),
                  label: const Text('QR'),
                ),
              ],
            ),
          ],
        ),
      );

  Widget _cloudCard(StockealoColors c) => _card(
        c,
        color: c.warningSoft,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Activa la nube para tu tienda', style: AppText.body(context, weight: FontWeight.w700)),
            const SizedBox(height: AppSpace.xs),
            Text(
              'La tienda muestra los productos guardados en la nube. Hoy tu inventario está solo en este celular.',
              style: AppText.small(context),
            ),
            const SizedBox(height: AppSpace.sm),
            TextButton(onPressed: _turnOnCloud, child: const Text('Activar la nube y subir mis productos')),
          ],
        ),
      );


}
