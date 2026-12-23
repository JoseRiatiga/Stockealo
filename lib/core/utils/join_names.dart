/// «M», «M y L», «S, M y L». Con [max], las que no caben van como «y 2 más».
String joinNames(List<String> names, {int? max}) {
  if (names.isEmpty) return '';
  if (names.length == 1) return names.first;
  if (max != null && names.length > max) {
    return '${names.take(max).join(', ')} y ${names.length - max} más';
  }
  return '${names.take(names.length - 1).join(', ')} y ${names.last}';
}
