import '../auth/app_permissions.dart';
import '../auth/app_role.dart';
import '../models/user_model.dart';
import 'routes.dart';

/// Maps routes to the permission required to access them.
///
/// This is enforced at the router level (deep-link safe) and reused
/// by navigation (drawer/tabs) to avoid duplicating logic.
class RouteAccess {
  static bool requiresMultiWarehouseFeature(String location) {
    final path = location.split('?').first;
    return path == Routes.configuracionAlmacenes ||
        path == Routes.catalogoKardex ||
        path.startsWith('${Routes.configuracionAlmacenes}/') ||
        path.startsWith('${Routes.catalogoKardex}/');
  }

  static bool requiresWholesalePriceListsFeature(String location) {
    final path = location.split('?').first;
    return path == Routes.listasPrecios ||
        path.startsWith('${Routes.listasPrecios}/');
  }

  static AppPermission? permissionForLocation(String location) {
    final path = location.split('?').first;

    // Exact matches first
    switch (path) {
      case Routes.profile:
        return AppPermission.viewProfile;
      case Routes.misPagos:
        return AppPermission.viewMyPayments;
      case Routes.ponche:
      case Routes.poncheHistorial:
      case Routes.publicidadGaleria:
        return null;
      case Routes.catalogo:
      case Routes.catalogoStock:
      case Routes.catalogoCategorias:
      case Routes.catalogoConteo:
        return AppPermission.viewCatalog;
      case Routes.listasPrecios:
        return AppPermission.managePriceLists;
      case Routes.catalogoKardex:
        return AppPermission.viewInventoryHistory;
      case Routes.ventasBase:
      case Routes.ventas:
        return AppPermission.viewSalesReports;
      case Routes.compras:
      case Routes.comprasLista:
      case Routes.comprasSuplidores:
      case Routes.comprasFacturas:
      case Routes.comprasPorComprar:
        return AppPermission.viewPurchases;
      case Routes.ventasLista:
      case Routes.ventasCreditos:
      case Routes.caja:
      case Routes.cajaRegistrarIngreso:
      case Routes.cajaRegistrarSalida:
      case Routes.cajaMovimientos:
      case Routes.cajaRegistrarGasto:
      case Routes.cajaGastosHistorial:
      case Routes.cajaTurnosHistorial:
      case Routes.registrarVenta:
        return AppPermission.viewSales;
      case Routes.serviceOrders:
      case Routes.serviceOrderCommissions:
      case Routes.serviceOrderCreate:
      case Routes.mediaGallery:
      case Routes.galeriaPublicidad:
        return null;
      case Routes.cotizaciones:
      case Routes.cotizacionesHistorial:
        return AppPermission.viewQuotes;
      case Routes.clientes:
      case Routes.clienteNuevo:
        return AppPermission.viewClients;
      case Routes.nomina:
        return AppPermission.managePayroll;
      case Routes.manualInterno:
        return null;
      case Routes.contabilidad:
      case Routes.contabilidadCierresDiarios:
      case Routes.contabilidadDepositos:
      case Routes.contabilidadPagosPendientes:
        return AppPermission.viewAccounting;
      case Routes.administracion:
      case Routes.administracionPonches:
      case Routes.administracionVentas:
      case Routes.administracionComisiones:
      case Routes.administracionCotizaciones:
        return null;
      case Routes.apps:
      case Routes.licencias:
      case Routes.actualizaciones:
        return AppPermission.manageSettings;
      case Routes.configuracion:
      case Routes.configuracionEmpresa:
      case Routes.configuracionImpresora:
      case Routes.configuracionParametros:
      case Routes.configuracionDocumentos:
        return AppPermission.manageSettings;
      case Routes.configuracionAlmacenes:
        return AppPermission.manageWarehouses;
      case Routes.whatsapp:
        return null;
      case Routes.planes:
      case Routes.planesCatalogo:
      case Routes.planesPago:
      case Routes.planesHistorial:
        // Planes y renovacion estan disponibles para cualquier rol: con la
        // licencia vencida es la unica salida. Comprar y subir comprobante lo
        // valida el servidor (solo propietario o administrador).
        return null;
      case Routes.publicidad:
      case Routes.publicidadInvestigacion:
      case Routes.publicidadEstados:
      case Routes.publicidadCampanas:
      case Routes.publicidadMarketplace:
        return null;
      case Routes.whatsappCrm:
        return null;
      case Routes.crmComercial:
        return null;
      case Routes.sitioWeb:
        return null;
      case Routes.redTecnica:
        return null;
      case Routes.redTecnicaPublicForm:
        return null;
      case Routes.amonestaciones:
        return null;
      case Routes.misAmonestacionesPendientes:
        return null;
      case Routes.users:
      case Routes.user:
        return AppPermission.manageUsers;
    }

    // Prefix matches (parameterized routes)
    if (path.startsWith('/clientes/')) {
      return AppPermission.viewClients;
    }
    if (path.startsWith('${Routes.ponche}/')) {
      return null;
    }
    if (path.startsWith('${Routes.serviceOrders}/')) {
      return null;
    }
    if (path.startsWith('/users/')) {
      return AppPermission.manageUsers;
    }
    if (path.startsWith('${Routes.contabilidad}/')) {
      return AppPermission.viewAccounting;
    }
    if (path.startsWith('/amonestaciones/')) {
      return null;
    }
    if (path.startsWith('${Routes.administracion}/')) {
      return null;
    }
    if (path.startsWith('${Routes.publicidad}/')) {
      return null;
    }
    if (path.startsWith('${Routes.sitioWeb}/')) {
      return null;
    }
    if (path.startsWith('${Routes.redTecnica}/') &&
        path != Routes.redTecnicaPublicForm) {
      return null;
    }
    return null;
  }

  static String defaultHomeForRole(AppRole role) {
    if (hasPermission(role, AppPermission.viewQuotes)) {
      return Routes.cotizaciones;
    }
    if (hasPermission(role, AppPermission.viewClients)) {
      return Routes.clientes;
    }
    if (hasPermission(role, AppPermission.viewSales)) {
      return Routes.ventasLista;
    }
    if (hasPermission(role, AppPermission.viewCatalog)) {
      return Routes.catalogo;
    }

    return Routes.profile;
  }

  static String defaultHomeForUser(UserModel? user) {
    if (hasUserPermission(user, AppPermission.viewQuotes)) {
      return Routes.cotizaciones;
    }
    if (hasUserPermission(user, AppPermission.viewClients)) {
      return Routes.clientes;
    }
    if (hasUserPermission(user, AppPermission.viewSales)) {
      return Routes.ventasLista;
    }
    if (hasUserPermission(user, AppPermission.viewCatalog)) {
      return Routes.catalogo;
    }

    return Routes.profile;
  }

  /// Back navigation must not redirect a restricted user to the same screen.
  /// This chooses an existing permitted route; it never grants a permission.
  static String? safeBackDestinationForUser({
    required UserModel user,
    required String currentLocation,
    required String? preferredLocation,
  }) {
    if (preferredLocation == null) return null;
    final currentPath = currentLocation.split('?').first;
    for (var candidate in [
      preferredLocation,
      defaultHomeForUser(user),
      Routes.profile,
    ]) {
      final originalCandidate = candidate;
      final path = candidate.split('?').first;
      // Resolve the same aliases as the router before checking access.
      if (path == Routes.registrarVenta) candidate = Routes.cotizaciones;
      if (path == Routes.home) candidate = defaultHomeForUser(user);
      if (candidate.split('?').first == currentPath) continue;
      final required = permissionForLocation(candidate);
      if (required == null || hasUserPermission(user, required)) {
        return originalCandidate;
      }
    }
    return null;
  }
}
