import '../../../suppliers/presentation/widgets/supplier_picker.dart';
import '../../../../core/utils/money_input.dart';
import 'package:flutter/foundation.dart' show kIsWeb, Uint8List;
import 'package:flutter/material.dart';
import '../../models/price_tier.dart';
import '../widgets/price_tiers_editor.dart';
import '../../../pro/data/pro_service.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:uuid/uuid.dart';
import '../../../../core/theme/app_tokens.dart';
import '../../../../core/utils/code_generator.dart';
import '../../../../core/utils/currency_formatter.dart';
import '../../../../core/utils/image_helper.dart';
import '../../data/product_image_service.dart';
import '../../data/product_repository.dart';
import '../../../../core/utils/paste_image.dart';
import '../../../../core/widgets/app_toast.dart';
import '../../data/product_form_texts.dart';
import '../../data/stock_alerts.dart';
import '../../models/category.dart';
import '../../models/pack.dart';
import '../../models/product.dart';
import '../../models/product_variant.dart';
import '../widgets/category_name_dialog.dart';
import '../widgets/manage_categories_modal.dart';
import '../widgets/product_image_view.dart';
import '../widgets/variant_editor.dart';
import '../../../../core/widgets/image_source_picker_modal.dart';
import '../../../auth/data/auth_repository.dart';
import '../../../team/data/team_repository.dart';
import '../../../../core/codes/code_reader.dart';
import '../../../../core/codes/barcode_check.dart';
import '../../../../core/design/app_dialog.dart';
import '../../../../core/design/content_width.dart';
import '../../../../core/design/filter_tabs.dart';
import '../../../profile/presentation/widgets/business_stock_alerts.dart';
import '../../../../core/permissions/permissions.dart';
import '../../data/pricing.dart';
import '../widgets/lots_widgets.dart';
import '../../data/product_templates.dart';
import '../../../store/presentation/widgets/store_qr_sheet.dart';

class ProductFormScreen extends StatefulWidget {
  final Product? productToEdit;
  final String businessId;
  final String? userRole;

  /// Desde una entrada de mercancía: el producto se crea en 0 y las cantidades
  /// escritas se devuelven aquí para sumarlas con la entrada (no se cuentan dos veces)
  final ValueChanged<Product>? onCreatedForPurchase;

  /// Proveedor ya elegido (el de la entrada)
  final String? initialSupplierId;

  const ProductFormScreen({
    super.key,
    this.productToEdit,
    required this.businessId,
    this.userRole,
    this.onCreatedForPurchase,
    this.initialSupplierId,
  });

  @override
  State<ProductFormScreen> createState() => _ProductFormScreenState();
}

class _ProductFormScreenState extends State<ProductFormScreen> {
  final _formKey = GlobalKey<FormState>();
  final _repository = ProductRepository();

  late TextEditingController _codeController;
  late TextEditingController _nameController;
  late TextEditingController _descriptionController;

  /// Marca (0.16.0)
  late TextEditingController _brandController;
  late TextEditingController _purchasePriceController;
  late TextEditingController _salePriceController;

  /// Precio de antes (oferta en la tienda en línea)
  late TextEditingController _comparePriceController;
  late TextEditingController _stockController;
  late TextEditingController _minStockController;

  // Viene en paquete (0.18.37)
  late TextEditingController _packUnitsController;
  late TextEditingController _packCostController;
  late TextEditingController _packPriceController;
  late TextEditingController _packCodeController;
  bool _packOn = false;

  /// El último costo que se escribió fue el del paquete: es el que manda
  bool _packCostLast = false;

  /// Insumo: lo gasta el negocio, no se vende (0.18.37)
  bool _isSupply = false;

  /// «Avísame cuando quede poco» y si el número va en paquetes
  bool _alertOn = false;
  bool _alertInPacks = false;

  /// El interruptor general «Avisos de stock» del negocio
  bool _businessAlerts = true;

  /// «¿Para qué usarás Stockealo?»: cambia los ejemplos y las variantes que se cargan
  String? _businessKind;

  /// «Más opciones» empieza cerrado
  bool _moreOpen = false;
  final _moreKey = GlobalKey();

  String? _photoPath;
  bool _isUploadingPhoto = false;

  /// Id fijo desde que se abre el formulario: la foto se guarda en la nube con él
  /// antes de guardar el producto
  late final String _productId = widget.productToEdit?.id ?? const Uuid().v4();
  void Function()? _stopPasteListener;

  /// La ventana de opciones de foto está abierta
  bool _photoPickerOpen = false;
  String? _selectedCategory;
  List<Category> _categories = [];
  bool _isLoading = false;

  // Variantes (tallas y colores)
  bool _hasVariants = false;

  /// Controla vencimiento por lote (0.16.0, fase 2b)
  bool _tracksExpiry = false;

  /// Precio por cantidad (0.17.0, Pro)
  late List<PriceTier> _priceTiers = widget.productToEdit?.priceTiers ?? const [];

  /// Plantilla del negocio: decide si un producto nuevo viene con lote encendido
  ProductTemplate? _template;

  /// La persona movió el interruptor de lote: ya no se cambia solo con la categoría
  bool _expiryTouched = false;

  /// Producto nuevo: lote encendido según la plantilla y la categoría (0.16.3)
  void _applyExpiryDefault() {
    if (widget.productToEdit != null || _expiryTouched || _template == null) return;
    _tracksExpiry = _template!.expiryByDefault(_selectedCategory);
  }
  final _variants = VariantEditorController();

  // Proveedor principal (opcional)
  late String? _supplierId = widget.productToEdit?.supplierId ?? widget.initialSupplierId;

  bool get isEditing => widget.productToEdit != null;

  @override
  void initState() {
    super.initState();
    final p = widget.productToEdit;

    _codeController = TextEditingController(text: p?.code ?? CodeGenerator.generateUniqueCode());
    _nameController = TextEditingController(text: p?.name ?? '');
    _descriptionController = TextEditingController(text: p?.description ?? '');
    _brandController = TextEditingController(text: p?.brand ?? '');
    _purchasePriceController = TextEditingController(
      text: p != null && p.purchasePrice > 0 ? _priceText(p.purchasePrice) : '',
    );
    // El precio del negocio, aunque se esté en una sede con precio propio (0.18.12):
    // el de la sede se cambia en «Precio en cada sede» del detalle
    final businessPrice = p?.businessPrice ?? p?.salePrice ?? 0;
    _salePriceController = TextEditingController(
      text: businessPrice > 0 ? _priceText(businessPrice) : '',
    );
    _comparePriceController = TextEditingController(
      text: p?.comparePrice != null && p!.comparePrice! > 0 ? _priceText(p.comparePrice!) : '',
    );
    _stockController = TextEditingController(text: p?.stock.toString() ?? '0');
    _isSupply = p?.isSupply ?? false;
    _packOn = p?.hasPack ?? false;
    _packUnitsController = TextEditingController(text: _packOn ? '${p!.packUnits}' : '');
    _packCostController = TextEditingController(text: _packOn ? _priceOrEmpty(_noCents ? p!.packCost.roundToDouble() : p!.packCost) : '');
    _packPriceController = TextEditingController(text: _packOn ? _priceOrEmpty(p!.packPrice ?? 0) : '');
    _packCodeController = TextEditingController(text: p?.packCode ?? '');
    // Un costo por unidad con centavos salió de un paquete: manda el del paquete
    _packCostLast = _packOn && _noCents && p!.purchasePrice != p.purchasePrice.roundToDouble();
    // El aviso (0.18.37): apagado en un producto nuevo. El mínimo se guarda en unidades
    _alertOn = p?.stockAlert ?? false;
    _alertInPacks = _packOn && p!.alertInPacks && p.minStock % p.packUnits! == 0;
    _minStockController = TextEditingController(
        text: p == null || (!p.stockAlert && p.minStock == 0) ? '' : '${_alertInPacks ? p.minStock ~/ p.packUnits! : p.minStock}');
    _loadBusinessAlerts();
    VariantPreset.businessKind(p?.businessId ?? widget.businessId).then((kind) {
      if (mounted) setState(() => _businessKind = kind);
    });
    _photoPath = p?.photoPath;
    _tracksExpiry = p?.tracksExpiry ?? false;
    // Producto nuevo en una droguería (siempre) o en lo perecedero de una tienda de barrio
    if (p == null) {
      ProductTemplate.applied(widget.businessId).then((t) {
        if (!mounted) return;
        setState(() {
          _template = t;
          _applyExpiryDefault();
        });
      });
    }
    if (p != null) {
      // Editar: las cantidades guardadas se cambian con «Ajustar stock físico» (0.16.7)
      _variants.lockExistingStock = true;
      _selectedCategory = p.category;
      _hasVariants = p.hasVariants;
      if (p.hasVariants) {
        if (p.variants.isNotEmpty) {
          _variants.load(p.variants);
        } else {
          _loadExistingVariants(p.id);
        }
      }
    }
    _variants.addListener(_updateTotalStockFromVariants);
    _updateTotalStockFromVariants();

    _checkRoleSecurity();
    _loadCategories();
    // En la web: pegar una imagen copiada (Ctrl+V) la pone como foto del producto
    _stopPasteListener = listenForPastedImages((image) {
      if (!mounted || _isUploadingPhoto) return;
      // La ventana de opciones de foto tapa el resultado: se cierra al pegar
      if (_photoPickerOpen) {
        Navigator.of(context, rootNavigator: true).popUntil((route) => route is! PopupRoute);
        Navigator.of(context).popUntil((route) => route is! PopupRoute);
      }
      _uploadPhotoBytes(image.bytes, image.mimeType, pasted: true);
    });
  }

  Future<void> _loadExistingVariants(String productId) async {
    final list = await _repository.getVariantsForProduct(productId);
    if (list.isNotEmpty && mounted) {
      setState(() => _hasVariants = true);
      _variants.load(list);
    }
  }

  Future<void> _loadBusinessAlerts() async {
    final on = await StockAlerts.businessOn(widget.productToEdit?.businessId ?? widget.businessId);
    if (mounted) setState(() => _businessAlerts = on);
  }

  void _updateTotalStockFromVariants() {
    if (!_hasVariants) return;
    final total = '${_variants.totalStock}';
    if (_stockController.text != total) _stockController.text = total;
  }

  Future<void> _checkRoleSecurity() async {
    final user = AuthRepository.instance.currentUser;
    if (user != null) {
      final role = widget.userRole ??
          await TeamRepository.instance.getUserRoleInBusiness(
            businessId: widget.businessId,
            userId: user.id,
            userEmail: user.email,
          );
      if (!Permissions.can(role, Perm.productsEdit) && mounted) {
        AppToast.show(context, message: 'Acceso restringido: Solo administradores pueden gestionar productos', type: ToastType.error);
        Navigator.pop(context);
      }
    }
  }

  @override
  void dispose() {
    _codeController.dispose();
    _nameController.dispose();
    _descriptionController.dispose();
    _brandController.dispose();
    _purchasePriceController.dispose();
    _salePriceController.dispose();
    _comparePriceController.dispose();
    _stockController.dispose();
    _minStockController.dispose();
    _packUnitsController.dispose();
    _packCostController.dispose();
    _packPriceController.dispose();
    _packCodeController.dispose();
    _variants.dispose();
    _stopPasteListener?.call();
    super.dispose();
  }

  Future<void> _loadCategories() async {
    final cats = await _repository.getCategories(widget.businessId);
    if (!mounted) return;
    setState(() {
      _categories = cats;
      if (_categories.isNotEmpty) {
        if (_selectedCategory == null || !_categories.any((c) => c.name == _selectedCategory)) {
          _selectedCategory = _categories.first.name;
        }
      } else {
        _selectedCategory = null;
      }
      _applyExpiryDefault();
    });
  }

  Future<void> _pickImage(ImageSource source) async {
    // En la web no hay archivos locales: la foto elegida se sube de una vez a la nube
    // (antes quedaba un enlace temporal del navegador que se perdía al recargar)
    if (kIsWeb) {
      final picked = await ImageHelper.pickBytes(source);
      if (picked != null && mounted) await _uploadPhotoBytes(picked.bytes, picked.mimeType);
      return;
    }
    final path = source == ImageSource.camera
        ? await ImageHelper.pickFromCamera()
        : await ImageHelper.pickFromGallery();

    if (path != null && mounted) {
      setState(() {
        _photoPath = path;
      });
    }
  }

  String get _photoBusinessId => widget.productToEdit?.businessId ?? widget.businessId;

  Future<void> _uploadPhotoBytes(Uint8List bytes, String? mimeType, {bool pasted = false}) async {
    setState(() => _isUploadingPhoto = true);
    if (pasted) AppToast.showInfo(context, 'Pegando la foto...');
    try {
      final url = await ProductImageService.instance.uploadBytes(
        businessId: _photoBusinessId,
        productId: _productId,
        bytes: bytes,
        mimeType: mimeType,
      );
      if (mounted) {
        setState(() => _photoPath = url);
        AppToast.showSuccess(context, pasted ? 'Listo, pegamos la foto del producto.' : 'Listo, subimos la foto.');
      }
    } on ProductImageException catch (e) {
      if (mounted) AppToast.showError(context, e.message);
    } finally {
      if (mounted) setState(() => _isUploadingPhoto = false);
    }
  }

  Future<void> _photoFromLink() async {
    final link = await showDialog<String>(context: context, builder: (_) => const _PhotoLinkDialog());
    if (link == null || !mounted) return;
    setState(() => _isUploadingPhoto = true);
    try {
      final url = await ProductImageService.instance.importFromUrl(
        businessId: _photoBusinessId,
        productId: _productId,
        url: link,
      );
      if (mounted) {
        setState(() => _photoPath = url);
        AppToast.showSuccess(context, 'Listo, trajimos la foto.');
      }
    } on ProductImageException catch (e) {
      if (mounted) AppToast.showError(context, e.message);
    } finally {
      if (mounted) setState(() => _isUploadingPhoto = false);
    }
  }

  Future<void> _showImagePickerModal() async {
    _photoPickerOpen = true;
    await ImageSourcePickerModal.show(
      context,
      title: 'Foto del Producto',
      subtitle: 'Elige cómo capturar o subir la imagen del producto',
      hasExistingImage: _photoPath != null && _photoPath!.trim().isNotEmpty,
      onSelected: (source) => _pickImage(source),
      onLink: _photoFromLink,
      footerHint: canPasteImages
          ? 'También puedes copiar una imagen y pegarla aquí con Ctrl+V mientras editas el producto.'
          : null,
      onRemove: () {
        setState(() {
          _photoPath = null;
        });
      },
    );
    _photoPickerOpen = false;
  }

  /// El lector de códigos con la revisión del último número y el aviso si otro
  /// producto ya tiene ese código
  Future<void> _scanBarcode() async {
    final scannedCode = await CodeReader.pick(
      context,
      caption: widget.productToEdit == null ? 'Nuevo producto' : 'Editar producto',
      initial: _codeController.text.trim().isEmpty ? null : _codeController.text.trim(),
      ownerOf: (code) async {
        final other = await _repository.getProductByCode(code, widget.businessId);
        return other == null || other.id == widget.productToEdit?.id ? null : other.name;
      },
      confirmLabel: 'Usar este código',
    );
    if (scannedCode != null && scannedCode.isNotEmpty) {
      setState(() {
        _codeController.text = scannedCode;
      });
    }
  }

  Future<void> _showAddCategoryDialog() async {
    final result = await CategoryNameDialog.show(context, existing: [for (final c in _categories) c.name]);
    if (result == null || result.isEmpty) return;

    // Si ya existía con otra escritura ("ropa" / "Ropa"), se elige esa en vez de repetirla
    final same = _categories.where((c) => c.name.trim().toLowerCase() == result.toLowerCase());
    if (same.isEmpty) {
      await _repository.addCategory(result, widget.businessId);
      await _loadCategories();
    }
    if (!mounted) return;
    setState(() {
      _selectedCategory = same.isNotEmpty ? same.first.name : result;
      _applyExpiryDefault();
    });
  }

  Future<void> _openManageCategoriesModal() async {
    final changed = await ManageCategoriesModal.show(context, widget.businessId);
    if (changed == true || mounted) {
      await _loadCategories();
      setState(() {
        if (!_categories.any((c) => c.name == _selectedCategory)) {
          _selectedCategory = _categories.isNotEmpty ? _categories.first.name : null;
        }
      });
    }
  }

  /// Precio de antes que no sirve; se usa en el campo y para abrir «Más opciones» si
  /// estaba cerrado
  String? get _compareProblem {
    final before = _price(_comparePriceController.text);
    return !_isSupply && before > 0 && before <= _price(_salePriceController.text) ? 'Debe ser mayor al precio de venta' : null;
  }

  /// Un precio por cantidad que ya no baja del precio normal (se bajó el precio de venta)
  bool get _tiersProblem =>
      !_isSupply &&
      _price(_salePriceController.text) > 0 &&
      PriceTier.clean(_priceTiers, basePrice: _price(_salePriceController.text)).length < _priceTiers.length;

  Future<void> _saveProduct() async {
    final moreProblem = _compareProblem != null || _tiersProblem;
    final valid = _formKey.currentState!.validate();
    if (moreProblem) {
      // Lo que falla está escondido: se abre solo y se muestra
      setState(() => _moreOpen = true);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final box = _moreKey.currentContext;
        if (box != null && box.mounted) Scrollable.ensureVisible(box, duration: const Duration(milliseconds: 250));
      });
      if (valid) AppToast.showWarning(context, 'Revisa «Precio por cantidad»: debe ser menor al precio de venta.');
    }
    if (!valid || moreProblem) {
      if (!valid) AppToast.showWarning(context, 'Revisa lo que está en rojo.');
      return;
    }

    if (_selectedCategory == null || _selectedCategory!.trim().isEmpty) {
      AppToast.show(context, message: 'Por favor crea o selecciona una categoría pulsando el botón +', type: ToastType.warning);
      return;
    }

    // El código: que cuadre el último número y que no lo tenga otro producto
    final code = _codeController.text.trim();
    final packCode = _usesPack ? _packCodeController.text.trim() : '';
    for (final one in [code, if (packCode.isNotEmpty) packCode]) {
      final check = BarcodeCheck.of(one);
      if (!check.valid) {
        AppToast.showWarning(context, 'El código no cuadra: el último número debería ser ${check.expected}. Revísalo con el lector.');
        return;
      }
    }

    final businessId = widget.productToEdit?.businessId ?? widget.businessId;
    final purchasePrice = _unitCost;
    final salePrice = _isSupply ? 0.0 : _price(_salePriceController.text);
    final packPrice = _usesPack && !_isSupply ? _price(_packPriceController.text) : 0.0;
    final alertNumber = int.tryParse(_minStockController.text.trim());
    // Sin aviso se conserva el mínimo que tenía
    final minStock = _alertOn && alertNumber != null
        ? alertNumber * (_minInPacks ? _packUnits! : 1)
        : widget.productToEdit?.minStock ?? 0;
    final productId = _productId;
    final now = DateTime.now();

    List<ProductVariant> variants = [];
    if (_hasVariants) {
      final problem = _variants.validate();
      if (problem != null) {
        AppToast.show(context, message: '$problem O desactiva la opción de variantes.', type: ToastType.info);
        return;
      }
      variants = _variants.build(businessId: businessId, productId: productId, now: now);
    }

    var product = Product(
      id: productId,
      businessId: businessId,
      code: code,
      name: _nameController.text.trim(),
      description: _descriptionController.text.trim().isEmpty ? null : _descriptionController.text.trim(),
      category: _selectedCategory!,
      brand: _brandController.text.trim().isEmpty ? null : _brandController.text.trim(),
      purchasePrice: purchasePrice,
      salePrice: salePrice,
      comparePrice: !_isSupply && _price(_comparePriceController.text) > salePrice ? _price(_comparePriceController.text) : null,
      stock: 0,
      minStock: minStock,
      photoPath: _photoPath,
      createdAt: widget.productToEdit?.createdAt ?? now,
      updatedAt: now,
      hasVariants: _hasVariants,
      variants: variants,
      supplierId: _supplierId,
      tracksExpiry: _tracksExpiry && !_hasVariants,
      priceTiers: _isSupply ? const [] : PriceTier.clean(_priceTiers, basePrice: salePrice),
      stockAlert: _alertOn,
      packUnits: _usesPack ? _packUnits : null,
      packPrice: packPrice > 0 ? packPrice : null,
      packCode: packCode.isEmpty ? null : packCode,
      alertInPacks: _minInPacks,
      isSupply: _isSupply,
    );

    final codeProblem = await _repository.codeProblem(product);
    if (!mounted) return;
    if (codeProblem != null) {
      AppToast.showError(context, codeProblem);
      return;
    }

    setState(() => _isLoading = true);

    try {
      // Al editar, el stock sale de la base (no se escribe aquí y pudo cambiar con una
      // venta mientras el formulario estaba abierto)
      final saved = isEditing ? await _repository.getProductById(productId, businessId) : null;
      // Variantes ya guardadas: su cantidad de la base, no la del formulario
      if (saved != null && _hasVariants) {
        final current = {for (final v in saved.variants) v.id: v.stock};
        variants = [for (final v in variants) current.containsKey(v.id) ? v.copyWith(stock: current[v.id]) : v];
      }
      product = product.copyWith(
        variants: variants,
        stock: _hasVariants
            ? variants.fold<int>(0, (sum, v) => sum + v.stock)
            : (saved?.stock ?? int.tryParse(_stockController.text.trim()) ?? 0),
      );

      final forPurchase = widget.onCreatedForPurchase;
      if (isEditing) {
        await _repository.updateProduct(product);
      } else if (forPurchase != null) {
        await _repository.insertProduct(product.copyWith(
          stock: 0,
          variants: [for (final v in variants) v.copyWith(stock: 0)],
        ));
        forPurchase(product);
      } else {
        await _repository.insertProduct(product);
      }

      if (mounted) {
        // Precio por cantidad sin Pro (0.17.1): queda guardado y se activa con Pro
        final tiersWaiting = product.priceTiers.isNotEmpty && !ProService.instance.status.value.active;
        AppToast.show(
          context,
          message: tiersWaiting
              ? 'Producto guardado. El precio por cantidad se activa con Stockealo Pro.'
              : (isEditing ? 'Producto actualizado con éxito' : '¡Producto guardado exitosamente!'),
          type: tiersWaiting ? ToastType.info : ToastType.success,
        );
        Navigator.pop(context, true);
      }
    } catch (e) {
      if (mounted) {
        AppToast.show(context, message: 'Error al guardar: $e', type: ToastType.error);
      }
    } finally {
      if (mounted) {
        setState(() {
          _isLoading = false;
        });
      }
    }
  }

  // Precios (0.16.9): con puntos de mil si la moneda no usa centavos (peso colombiano);
  // con decimales si los usa (dólar: «2.50» es dos dólares y medio, no 250)
  static bool get _noCents => CurrencyFormatter.noCents;
  static List<TextInputFormatter>? get _priceFormatters => _noCents ? MoneyInput.formatters : null;
  static TextInputType get _priceKeyboard =>
      _noCents ? TextInputType.number : const TextInputType.numberWithOptions(decimal: true);

  static double _price(String text) =>
      _noCents ? MoneyInput.parse(text) : (double.tryParse(text.trim().replaceAll(',', '.')) ?? 0);

  static String _priceText(double v) =>
      _noCents ? MoneyInput.text(v) : (v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toStringAsFixed(2));

  static String _priceOrEmpty(double v) => v > 0 ? _priceText(v) : '';

  // ---------------------------------------------------------------------------
  // Viene en paquete (0.18.37)

  int? get _packUnits => int.tryParse(_packUnitsController.text.trim());

  /// Encendido y con cuántas trae ya escrito
  bool get _usesPack => _packOn && !_hasVariants && Pack.valid(_packUnits);
  bool get _minInPacks => _alertInPacks && _usesPack;

  /// Lo que cuesta cada unidad. Si lo último que se escribió fue el paquete, sale de ahí
  /// sin redondear: 7 unidades por $18.000 siguen sumando $18.000
  double get _unitCost {
    // Sin tocarlo se conserva tal cual estaba, con sus centavos
    final p = widget.productToEdit;
    if (_usesPack && _packCostLast) {
      final same = p != null && p.packUnits == _packUnits && _packCostController.text == _priceOrEmpty(p.packCost);
      return same ? p.purchasePrice : Pack.unitCost(_price(_packCostController.text), _packUnits!);
    }
    if (p != null && _purchasePriceController.text == _priceOrEmpty(p.purchasePrice)) return p.purchasePrice;
    return _price(_purchasePriceController.text);
  }

  /// Llena el costo que falta: manda el último que se escribió
  void _syncCosts() {
    if (!_usesPack) return;
    final units = _packUnits!;
    if (_packCostLast) {
      _purchasePriceController.text = _priceOrEmpty(_price(_packCostController.text) / units);
    } else {
      _packCostController.text = _priceOrEmpty(_price(_purchasePriceController.text) * units);
    }
  }

  void _togglePack(bool on) => setState(() {
        // Al apagarlo, el aviso vuelve a unidades
        if (!on && _minInPacks) {
          final n = int.tryParse(_minStockController.text.trim());
          if (n != null) _minStockController.text = '${n * _packUnits!}';
        }
        if (!on) _alertInPacks = false;
        _packOn = on;
        _packCostLast = false;
        _syncCosts();
      });

  void _setAlertInPacks(bool packs) {
    if (packs == _alertInPacks || !_usesPack) return;
    setState(() {
      final n = int.tryParse(_minStockController.text.trim());
      if (n != null) {
        _minStockController.text = '${packs ? ProductFormTexts.toPacks(n, _packUnits!) : n * _packUnits!}';
      }
      _alertInPacks = packs;
    });
  }

  Future<void> _toggleSupply(bool on) async {
    final p = widget.productToEdit;
    if (on && p != null && !p.isSupply && p.salePrice > 0) {
      final ok = await AppDialog.confirm(
        context: context,
        icon: Icons.inventory_outlined,
        title: '¿Convertirlo en insumo?',
        message: 'Deja de salir en Vender y en la tienda en línea, y al guardar se quita su precio de venta. '
            'Las ventas que ya hiciste no cambian.',
        confirmText: 'Convertir',
      );
      if (!ok || !mounted) return;
    }
    setState(() => _isSupply = on);
  }

  void _toggleVariants(bool on) {
    setState(() => _hasVariants = on);
    final start = VariantPreset.startFor(_businessKind);
    if (on && _variants.combos.isEmpty && start != null) _variants.applyPreset(start);
    _updateTotalStockFromVariants();
  }

  Future<void> _scanPackCode() async {
    final scanned = await CodeReader.pick(context,
        caption: 'Código del paquete',
        initial: _packCodeController.text.trim().isEmpty ? null : _packCodeController.text.trim(),
        confirmLabel: 'Usar este código');
    if (scanned != null && scanned.isNotEmpty && mounted) setState(() => _packCodeController.text = scanned);
  }

  // ---------------------------------------------------------------------------
  // Piezas

  /// Un bloque del formulario: título, algo a la derecha y sus campos
  Widget _block({required String title, Widget? trailing, required List<Widget> children}) => Padding(
        padding: const EdgeInsets.only(bottom: AppSpace.lg),
        child: Material(
          color: context.colors.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppRadius.card),
            side: BorderSide(color: context.colors.line),
          ),
          clipBehavior: Clip.antiAlias,
          child: Padding(
            padding: const EdgeInsets.all(AppSpace.lg),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(children: [Expanded(child: Text(title, style: AppText.title(context))), if (trailing != null) trailing]),
                const SizedBox(height: AppSpace.md),
                ...children,
              ],
            ),
          ),
        ),
      );

  /// Un interruptor dentro de un bloque, separado de lo de arriba por una línea
  Widget _switch({
    Key? key,
    IconData? icon,
    required String title,
    required String subtitle,
    required bool value,
    required ValueChanged<bool>? onChanged,
  }) =>
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SizedBox(height: AppSpace.md),
          Divider(height: 1, color: context.colors.line),
          const SizedBox(height: AppSpace.xs),
          SwitchListTile(
            key: key,
            contentPadding: EdgeInsets.zero,
            secondary: icon == null ? null : Icon(icon, color: context.colors.inkMuted),
            title: Text(title, style: AppText.body(context, weight: FontWeight.w700)),
            subtitle: Text(subtitle, style: AppText.small(context, color: context.colors.inkMuted)),
            value: value,
            onChanged: onChanged,
          ),
        ],
      );

  Widget _moneyField(
    TextEditingController controller,
    String label, {
    Key? key,
    String? hint,
    ValueChanged<String>? onChanged,
    String? Function(String?)? validator,
  }) =>
      TextFormField(
        key: key,
        controller: controller,
        keyboardType: _priceKeyboard,
        inputFormatters: _priceFormatters,
        decoration: InputDecoration(labelText: label, prefixText: r'$ ', hintText: hint ?? '0'),
        onChanged: (v) => setState(() => onChanged?.call(v)),
        validator: validator,
      );

  String? _salePriceProblem(String? v) {
    if (v == null || v.trim().isEmpty) return 'Requerido';
    if (_price(v) <= 0) return 'Mayor a 0';
    return null;
  }

  static Widget _pair(Widget a, Widget b) => Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [Expanded(child: a), const SizedBox(width: 12), Expanded(child: b)],
      );

  // ---------------------------------------------------------------------------
  // 1. Producto

  Widget _productBlock() => _block(title: 'Producto', children: [
        _photo(),
        const SizedBox(height: AppSpace.lg),
        TextFormField(
          controller: _nameController,
          decoration: InputDecoration(
            labelText: 'Nombre del producto *',
            hintText: 'Ej. Café Colombiano 500g, Llavero Acrílico...',
            prefixIcon: Icon(Icons.shopping_bag_outlined, color: context.colors.inkMuted),
          ),
          validator: (v) => v == null || v.trim().isEmpty ? 'Ingresa el nombre del producto' : null,
        ),
        const SizedBox(height: AppSpace.md),
        _categoryField(),
        const SizedBox(height: AppSpace.md),
        // Código de barras / SKU (asignación automática y lector)
        TextFormField(
          controller: _codeController,
          decoration: InputDecoration(
            labelText: 'Código de barras o SKU',
            hintText: 'Ej. STK-12345',
            helperText: isEditing ? null : 'Se crea solo. Toca el lector si el producto ya trae su código.',
            helperMaxLines: 2,
            prefixIcon: Icon(Icons.qr_code_2_outlined, color: context.colors.inkMuted),
            suffixIcon: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  icon: Icon(Icons.qr_code_scanner_outlined, color: context.colors.accent),
                  tooltip: 'Leer el código: cámara, foto o a mano',
                  onPressed: _scanBarcode,
                ),
                IconButton(
                  icon: Icon(Icons.refresh_outlined, color: context.colors.inkFaint, size: 20),
                  tooltip: 'Generar otro código automático',
                  onPressed: () => setState(() => _codeController.text = CodeGenerator.generateUniqueCode()),
                ),
              ],
            ),
          ),
          validator: (v) => v == null || v.trim().isEmpty ? 'Requerido' : null,
        ),
        _switch(
          key: const ValueKey('product-supply-switch'),
          title: '¿Es un insumo?',
          subtitle: _isSupply
              ? 'Lo gasta el negocio. No sale en Vender ni en la tienda en línea.'
              : ProductFormTexts.supplyHint(_businessKind),
          value: _isSupply,
          onChanged: _toggleSupply,
        ),
      ]);

  Widget _photo() {
    final hasPhoto = _photoPath != null && _photoPath!.trim().isNotEmpty;
    return Center(
      child: GestureDetector(
        onTap: _isUploadingPhoto ? null : _showImagePickerModal,
        child: Stack(
          children: [
            Container(
              width: 120,
              height: 120,
              decoration: BoxDecoration(
                color: context.colors.surfaceMuted,
                borderRadius: BorderRadius.circular(AppRadius.card),
                border: Border.all(color: context.colors.lineStrong),
              ),
              child: hasPhoto
                  ? ProductImageView(
                      imagePath: _photoPath,
                      width: 120,
                      height: 120,
                      borderRadius: BorderRadius.circular(AppRadius.card - 1),
                      iconSize: 40,
                    )
                  : Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(Icons.add_a_photo_outlined, size: 36, color: context.colors.accent),
                        const SizedBox(height: 6),
                        Text('Agregar foto', style: AppText.caption(context, weight: FontWeight.w700, color: context.colors.inkMuted)),
                      ],
                    ),
            ),
            if (_isUploadingPhoto)
              Positioned.fill(
                child: Container(
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.35),
                    borderRadius: BorderRadius.circular(AppRadius.card),
                  ),
                  child: const Center(child: CircularProgressIndicator(strokeWidth: 2.5, color: Colors.white)),
                ),
              ),
            if (hasPhoto)
              Positioned(
                bottom: 0,
                right: 0,
                child: CircleAvatar(
                  radius: 18,
                  backgroundColor: context.colors.accent,
                  child: const Icon(Icons.edit_outlined, size: 18, color: Colors.white),
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// Categoría con «+» para crearla al vuelo y el botón de gestionarlas
  Widget _categoryField() => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: InputDecorator(
                  decoration: InputDecoration(
                    labelText: 'Categoría *',
                    prefixIcon: Icon(Icons.category_outlined, color: context.colors.inkMuted),
                  ),
                  child: DropdownButtonHideUnderline(
                    child: DropdownButton<String>(
                      value: _categories.any((c) => c.name == _selectedCategory) ? _selectedCategory : null,
                      hint: Text(
                        _categories.isEmpty ? 'Sin categorías (Toca + para crear)' : 'Selecciona una categoría',
                        style: TextStyle(fontSize: AppText.sizeBody, color: context.colors.inkMuted),
                      ),
                      isDense: true,
                      isExpanded: true,
                      items: [for (final c in _categories) DropdownMenuItem<String>(value: c.name, child: Text(c.name))],
                      onChanged: (val) {
                        if (val == null) return;
                        setState(() {
                          _selectedCategory = val;
                          _applyExpiryDefault();
                        });
                      },
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              IconButton.filledTonal(
                onPressed: _showAddCategoryDialog,
                icon: const Icon(Icons.add_outlined),
                tooltip: 'Nueva categoría',
                style: IconButton.styleFrom(
                  backgroundColor: context.colors.accent.withValues(alpha: 0.12),
                  foregroundColor: context.colors.accent,
                  padding: const EdgeInsets.all(14),
                ),
              ),
              const SizedBox(width: 8),
              IconButton.filledTonal(
                onPressed: _openManageCategoriesModal,
                icon: const Icon(Icons.tune_outlined, size: 20),
                tooltip: 'Gestionar categorías',
                style: IconButton.styleFrom(
                  backgroundColor: context.colors.surfaceMuted,
                  foregroundColor: context.colors.inkMuted,
                  padding: const EdgeInsets.all(14),
                ),
              ),
            ],
          ),
          if (_categories.isEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 6, left: 4),
              child: Text('Aún no tienes categorías. Toca + para crear una.',
                  style: AppText.caption(context, weight: FontWeight.w500, color: context.colors.accent)),
            ),
        ],
      );

  // ---------------------------------------------------------------------------
  // 2. Precios (en un insumo, solo el costo)

  Widget _pricesBlock() {
    final c = context.colors;
    final label = AppText.small(context, color: c.inkMuted);
    final sale = _moneyField(_salePriceController, _packOn ? 'Por unidad *' : 'Precio de venta *',
        key: const ValueKey('product-sale-price'), validator: _salePriceProblem);
    return _block(
      title: _isSupply ? 'Costo' : 'Precios',
      trailing: MergeSemantics(
        child: InkWell(
          borderRadius: BorderRadius.circular(AppRadius.control),
          onTap: _hasVariants ? null : () => _togglePack(!_packOn),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('Viene en paquete', style: AppText.small(context, weight: FontWeight.w600, color: _hasVariants ? c.inkFaint : c.ink)),
              const SizedBox(width: AppSpace.sm),
              Switch(
                key: const ValueKey('product-pack-switch'),
                value: _packOn && !_hasVariants,
                onChanged: _hasVariants ? null : _togglePack,
              ),
            ],
          ),
        ),
      ),
      children: [
        if (_hasVariants)
          Padding(
            padding: const EdgeInsets.only(bottom: AppSpace.md),
            child: Text('«Viene en paquete» no se puede usar en un producto con variantes.', style: label),
          ),
        if (_packOn && !_hasVariants) ...[
          TextFormField(
            key: const ValueKey('product-pack-units'),
            controller: _packUnitsController,
            keyboardType: TextInputType.number,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(5)],
            decoration: InputDecoration(
              labelText: 'Unidades que trae el paquete',
              prefixIcon: Icon(Icons.inventory_2_outlined, size: 20, color: c.inkMuted),
            ),
            onChanged: (_) => setState(_syncCosts),
            validator: (v) => Pack.valid(int.tryParse((v ?? '').trim())) ? null : 'Escribe cuántas trae (2 o más)',
          ),
          const SizedBox(height: AppSpace.md),
          Text.rich(TextSpan(children: [
            TextSpan(text: 'Compra', style: label.copyWith(fontWeight: FontWeight.w700, color: c.ink)),
            const TextSpan(text: ' · escribe uno y la app llena el otro'),
          ], style: label)),
          const SizedBox(height: AppSpace.sm),
          _pair(
            _moneyField(_purchasePriceController, 'Por unidad', key: const ValueKey('product-cost'), onChanged: (_) {
              _packCostLast = false;
              _syncCosts();
            }),
            _moneyField(_packCostController, 'Por paquete', key: const ValueKey('product-pack-cost'), onChanged: (_) {
              _packCostLast = true;
              _syncCosts();
            }),
          ),
          if (!_isSupply) ...[
            const SizedBox(height: AppSpace.md),
            Text('Venta', style: label.copyWith(fontWeight: FontWeight.w700, color: c.ink)),
            const SizedBox(height: AppSpace.sm),
            _pair(sale, _moneyField(_packPriceController, 'Paquete (opcional)', key: const ValueKey('product-pack-price'))),
          ],
        ] else if (_isSupply)
          _moneyField(_purchasePriceController, 'Precio de compra', key: const ValueKey('product-cost'))
        else
          _pair(_moneyField(_purchasePriceController, 'Precio de compra', key: const ValueKey('product-cost')), sale),
        if (!_isSupply) ...[const SizedBox(height: AppSpace.sm), _marginChips()],
        const SizedBox(height: AppSpace.md),
        _profitNote(),
        if (_packOn && !_hasVariants) ...[
          const SizedBox(height: AppSpace.md),
          TextFormField(
            key: const ValueKey('product-pack-code'),
            controller: _packCodeController,
            decoration: InputDecoration(
              labelText: 'Código del paquete (opcional)',
              prefixIcon: Icon(Icons.qr_code_2_outlined, color: c.inkMuted),
              suffixIcon: IconButton(
                icon: Icon(Icons.qr_code_scanner_outlined, color: c.accent),
                tooltip: 'Leer el código del paquete',
                onPressed: _scanPackCode,
              ),
            ),
          ),
        ],
      ],
    );
  }

  /// Precio sugerido por margen (0.15.0): con el costo, un toque pone el precio.
  /// Siempre ocupa una fila del mismo alto, para que lo de abajo no salte (0.16.3)
  Widget _marginChips() {
    final cost = _unitCost;
    return SizedBox(
      height: 36,
      child: cost > 0
          ? ListView(
              scrollDirection: Axis.horizontal,
              children: [
                Center(child: Text('Precio para ganar', style: AppText.caption(context, color: context.colors.inkMuted))),
                for (final m in Pricing.margins)
                  Padding(
                    padding: const EdgeInsets.only(left: 6),
                    child: Center(
                      child: ActionChip(
                        visualDensity: VisualDensity.compact,
                        label: Text('$m % · ${CurrencyFormatter.format(Pricing.priceForMargin(cost, m))}', style: AppText.caption(context)),
                        onPressed: () => setState(
                            () => _salePriceController.text = _priceText(Pricing.priceForMargin(cost, m).roundToDouble())),
                      ),
                    ),
                  ),
              ],
            )
          : Align(
              alignment: Alignment.centerLeft,
              child: Text('Escribe el costo para ver precios sugeridos', style: AppText.caption(context, color: context.colors.inkFaint)),
            ),
    );
  }

  Widget _profitNote() {
    final c = context.colors;
    final salePrice = _price(_salePriceController.text);
    final cost = _unitCost;
    final packOn = _packOn && !_hasVariants;
    final note = ProductFormTexts.profit(
      unitCost: cost,
      unitPrice: salePrice,
      isSupply: _isSupply,
      packOn: packOn,
      packUnits: _packUnits,
      packCost: _packCostLast ? _price(_packCostController.text) : cost * (_packUnits ?? 0),
      packPrice: _price(_packPriceController.text),
    );
    final color = note.tone > 0 ? c.success : (note.tone < 0 ? c.danger : c.inkMuted);
    final style = AppText.small(context, weight: FontWeight.w700, color: color);
    return Container(
      key: const ValueKey('product-profit'),
      padding: const EdgeInsets.symmetric(horizontal: AppSpace.lg, vertical: 10),
      decoration: BoxDecoration(
        color: note.tone > 0 ? c.successSoft : (note.tone < 0 ? c.dangerSoft : c.surfaceMuted),
        borderRadius: BorderRadius.circular(AppRadius.control),
      ),
      child: Row(
        children: [
          Expanded(child: Text(note.text, style: style)),
          if (note.tone > 0 && !packOn) Text('Margen: ${((salePrice - cost) / salePrice * 100).toStringAsFixed(1)}%', style: style),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // 3. Inventario

  Widget _inventoryBlock() {
    final c = context.colors;
    final stock = int.tryParse(_stockController.text.trim()) ?? 0;
    return _block(title: 'Inventario', children: [
      if (!_hasVariants)
        TextFormField(
          key: const ValueKey('product-stock'),
          controller: _stockController,
          keyboardType: TextInputType.number,
          // Al editar no se escribe aquí: «Ajustar stock físico» en el detalle
          // deja el motivo en el historial (0.16.7, hallazgo 10)
          readOnly: isEditing,
          enabled: !isEditing,
          onChanged: (_) => setState(() {}),
          decoration: InputDecoration(
            helperText: [
              if (_usesPack && stock >= _packUnits!) '${Pack.stockText(stock, _packUnits!)}.',
              if (isEditing) 'Se cambia con «Ajustar stock físico», en el detalle.',
            ].join(' ').nullIfEmpty,
            helperMaxLines: 2,
            labelText: isEditing ? 'Stock actual' : (widget.onCreatedForPurchase != null ? 'Cantidad que llegó *' : 'Stock inicial *'),
            hintText: '0',
            prefixIcon: Icon(Icons.inventory_2_outlined, size: 20, color: c.inkMuted),
          ),
          validator: (v) {
            if (v == null || v.trim().isEmpty) return 'Requerido';
            final val = int.tryParse(v.trim());
            if (val == null || (!isEditing && val < 0)) return 'Mínimo 0';
            return null;
          },
        ),
      ..._alertSection(),
      _switch(
        key: const ValueKey('product-variants-switch'),
        icon: Icons.style_outlined,
        title: '¿Tiene variantes? (${VariantPreset.examplesFor(_businessKind)})',
        subtitle: _packOn && !_hasVariants ? 'No se puede usar en un producto que viene en paquete.' : 'Cada una con sus existencias.',
        value: _hasVariants,
        onChanged: _packOn && !_hasVariants ? null : _toggleVariants,
      ),
      if (_hasVariants) ...[
        const SizedBox(height: AppSpace.sm),
        VariantEditor(controller: _variants, photoPath: _photoPath, businessId: _photoBusinessId, productId: _productId),
      ],
      // Lotes con vencimiento (0.16.0, fase 2b)
      _switch(
        icon: Icons.event_outlined,
        title: 'Controla vencimiento por lote',
        subtitle: _hasVariants
            ? 'No disponible en productos con tallas o variantes.'
            : 'Cada entrada pide su fecha y lo vencido no se vende. Avisamos 30 días antes.',
        value: _tracksExpiry && !_hasVariants,
        onChanged: _hasVariants
            ? null
            : (v) => setState(() {
                  _tracksExpiry = v;
                  _expiryTouched = true;
                }),
      ),
      if (widget.productToEdit != null && _tracksExpiry && !_hasVariants && widget.productToEdit!.tracksExpiry) ...[
        const SizedBox(height: AppSpace.sm),
        ProductLotsSection(product: widget.productToEdit!),
      ],
    ]);
  }

  /// «Avísame cuando quede poco»: el interruptor del producto y con cuántas. Si el
  /// negocio tiene los avisos apagados, se dice y se lleva a donde se encienden
  List<Widget> _alertSection() {
    final c = context.colors;
    if (!_businessAlerts) {
      return [
        const SizedBox(height: AppSpace.md),
        Divider(height: 1, color: c.line),
        const SizedBox(height: AppSpace.sm),
        Row(
          children: [
            Icon(Icons.notifications_off_outlined, color: c.inkMuted),
            const SizedBox(width: AppSpace.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Avisos de stock apagados', style: AppText.body(context, weight: FontWeight.w700)),
                  Text('En todo el negocio', style: AppText.small(context, color: c.inkMuted)),
                ],
              ),
            ),
            if (Permissions.mine(Perm.businessInfo))
              TextButton(
                onPressed: () async {
                  await BusinessStockAlerts.open(context, widget.businessId);
                  await _loadBusinessAlerts();
                },
                child: const Text('Cambiar'),
              ),
          ],
        ),
      ];
    }
    final category = _categories.where((x) => x.name == _selectedCategory).firstOrNull;
    final muted = category != null && !category.stockAlert;
    final at = int.tryParse(_minStockController.text.trim());
    final field = TextFormField(
      key: const ValueKey('product-stock-alert'),
      controller: _minStockController,
      keyboardType: TextInputType.number,
      inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(6)],
      onChanged: (_) => setState(() {}),
      decoration: InputDecoration(labelText: _usesPack ? 'Cantidad' : 'Cuando queden'),
      validator: (v) => int.tryParse((v ?? '').trim()) == null ? 'Escribe un número' : null,
    );
    return [
      _switch(
        key: const ValueKey('product-stock-alert-switch'),
        icon: Icons.notifications_active_outlined,
        title: 'Avísame cuando quede poco',
        subtitle: !_alertOn
            ? 'Apagado: este producto no da avisos de stock.'
            : muted
                ? 'Avisos apagados en la categoría ${category.name}.'
                : ProductFormTexts.alert(at, inPacks: _minInPacks, packUnits: _usesPack ? _packUnits : null),
        value: _alertOn,
        onChanged: (v) => setState(() {
          _alertOn = v;
          if (v && _minStockController.text.trim().isEmpty) _minStockController.text = '3';
        }),
      ),
      if (_alertOn) ...[
        const SizedBox(height: AppSpace.sm),
        if (_usesPack)
          Row(
            children: [
              Expanded(child: field),
              const SizedBox(width: AppSpace.md),
              FilterTabs<bool>(
                options: const {false: 'Unidades', true: 'Paquetes'},
                value: _alertInPacks,
                onChanged: _setAlertInPacks,
              ),
            ],
          )
        else
          field,
      ],
    ];
  }

  // ---------------------------------------------------------------------------
  // 4. Más opciones: cerrado dice qué hay adentro

  Widget _moreBlock() {
    final c = context.colors;
    return Padding(
      key: _moreKey,
      padding: const EdgeInsets.only(bottom: AppSpace.lg),
      child: Material(
        color: c.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadius.card),
          side: BorderSide(color: c.line),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ListTile(
              key: const ValueKey('product-more'),
              contentPadding: const EdgeInsets.symmetric(horizontal: AppSpace.lg, vertical: AppSpace.xs),
              title: Text('Más opciones', style: AppText.title(context)),
              subtitle: Text(
                ProductFormTexts.moreSummary(
                  isSupply: _isSupply,
                  comparePrice: _price(_comparePriceController.text) > 0,
                  priceTiers: _priceTiers.isNotEmpty,
                  brand: _brandController.text.trim().isNotEmpty,
                  description: _descriptionController.text.trim().isNotEmpty,
                  supplier: _supplierId != null,
                ),
                style: AppText.small(context, color: c.inkMuted),
              ),
              trailing: Icon(_moreOpen ? Icons.expand_less_outlined : Icons.expand_more_outlined),
              onTap: () => setState(() => _moreOpen = !_moreOpen),
            ),
            // Cerrado sigue vivo: no se pierde lo escrito y se revisa al guardar
            Visibility(
              visible: _moreOpen,
              maintainState: true,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(AppSpace.lg, AppSpace.sm, AppSpace.lg, AppSpace.lg),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Visibility(
                      visible: !_isSupply,
                      maintainState: true,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          // Oferta en la tienda en línea: el precio de antes se ve tachado
                          _moneyField(_comparePriceController, 'Precio de antes (opcional)',
                              hint: 'Para mostrar «Oferta» en la tienda en línea', validator: (_) => _compareProblem),
                          const SizedBox(height: AppSpace.lg),
                          // Precio por cantidad (0.17.0, bloque B)
                          ValueListenableBuilder(
                            valueListenable: ProService.instance.status,
                            builder: (context, status, _) => PriceTiersEditor(
                              initial: _priceTiers,
                              salePrice: _price(_salePriceController.text),
                              enabled: true,
                              pro: status.active,
                              onChanged: (t) => setState(() => _priceTiers = t),
                            ),
                          ),
                          const SizedBox(height: AppSpace.lg),
                        ],
                      ),
                    ),
                    // Marca (0.16.0): la tienda en línea filtra por marca
                    TextFormField(
                      controller: _brandController,
                      textCapitalization: TextCapitalization.words,
                      maxLength: 60,
                      decoration: const InputDecoration(
                        labelText: 'Marca (opcional)',
                        hintText: 'Ej.: Elf Bar, Tecnoquímicas',
                        counterText: '',
                      ),
                    ),
                    const SizedBox(height: AppSpace.md),
                    TextFormField(
                      controller: _descriptionController,
                      maxLines: 2,
                      decoration: const InputDecoration(
                        labelText: 'Descripción o notas (opcional)',
                        hintText: 'Detalles adicionales, ubicación...',
                      ),
                    ),
                    const SizedBox(height: AppSpace.md),
                    SupplierToggleField(
                      businessId: widget.productToEdit?.businessId ?? widget.businessId,
                      supplierId: _supplierId,
                      onChanged: (id) => setState(() => _supplierId = id),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(isEditing ? 'Editar producto' : 'Nuevo producto'),
        actions: [
          // Compartir el producto con el link de la tienda (0.16.0, fase 3)
          if (isEditing && !widget.productToEdit!.isSupply)
            IconButton(
              tooltip: 'Compartir',
              icon: const Icon(Icons.share_outlined),
              onPressed: () => ProductShare.share(context, product: widget.productToEdit!),
            ),
        ],
      ),
      // 0.18.7: la lista ocupa todo el ancho (scroll con la rueda en cualquier lado) y el
      // formulario queda en la columna de 720. Todo queda armado (no es una lista
      // perezosa): si no, lo que no se ve no se revisa al guardar
      body: Stack(
        children: [
          LayoutBuilder(
            builder: (context, box) => Form(
              key: _formKey,
              child: SingleChildScrollView(
                padding: EdgeInsets.symmetric(horizontal: 16 + ContentWidth.gutter(box.maxWidth), vertical: 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _productBlock(),
                    _pricesBlock(),
                    _inventoryBlock(),
                    _moreBlock(),
                    SizedBox(
                      height: 52,
                      child: ElevatedButton.icon(
                        onPressed: _isLoading ? null : _saveProduct,
                        icon: const Icon(Icons.save_outlined),
                        label: Text(
                          isEditing ? 'Guardar cambios' : 'Crear producto',
                          style: const TextStyle(fontSize: AppText.sizeTitle, fontWeight: FontWeight.bold),
                        ),
                      ),
                    ),
                    SizedBox(height: MediaQuery.of(context).padding.bottom + 24),
                  ],
                ),
              ),
            ),
          ),
          if (_isLoading)
            Positioned.fill(
              child: ColoredBox(
                color: context.colors.paper.withValues(alpha: 0.7),
                child: const Center(child: CircularProgressIndicator()),
              ),
            ),
        ],
      ),
    );
  }
}

extension on String {
  String? get nullIfEmpty => isEmpty ? null : this;
}

/// Pegar el enlace del producto o de la imagen
class _PhotoLinkDialog extends StatefulWidget {
  const _PhotoLinkDialog();

  @override
  State<_PhotoLinkDialog> createState() => _PhotoLinkDialogState();
}

class _PhotoLinkDialogState extends State<_PhotoLinkDialog> {
  final _link = TextEditingController();

  @override
  void dispose() {
    _link.dispose();
    super.dispose();
  }

  Future<void> _pasteFromClipboard() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text?.trim();
    if (text != null && text.isNotEmpty) setState(() => _link.text = text);
  }

  void _submit() {
    if (_link.text.trim().isEmpty) return;
    Navigator.pop(context, _link.text.trim());
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return AppDialog(
title: 'Foto desde un enlace',
content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Pega el enlace de la página del producto (Shein, Temu, Mercado Libre, Amazon…) '
              'o el de la imagen. Traemos la foto principal y la guardamos con tu producto.',
              style: TextStyle(fontSize: AppText.sizeSmall, height: 1.4, color: c.inkMuted),
            ),
            const SizedBox(height: AppSpace.md),
            TextField(
              controller: _link,
              autofocus: true,
              keyboardType: TextInputType.url,
              decoration: InputDecoration(
                labelText: 'Enlace',
                hintText: 'https://…',
                suffixIcon: IconButton(
                  tooltip: 'Pegar',
                  icon: const Icon(Icons.content_paste_outlined),
                  onPressed: _pasteFromClipboard,
                ),
              ),
              onChanged: (_) => setState(() {}),
              onSubmitted: (_) => _submit(),
            ),
            const SizedBox(height: AppSpace.sm),
            Text(
              'Usa fotos que tengas permiso de usar.',
              style: TextStyle(fontSize: AppText.sizeCaption, color: c.inkFaint),
            ),
          ],
        ),
      ),
actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancelar')),
        FilledButton(
          onPressed: _link.text.trim().isEmpty ? null : _submit,
          child: const Text('Traer foto'),
        ),
      ],
);
  }
}
