/// Gender enum for profiles and search filters.
///
/// [apiValue] mirrors `GenderEnum` in backend/app/models/enums.py.
enum Gender {
  male('Male', 'MALE'),
  female('Female', 'FEMALE'),
  other('Other', 'OTHER');

  const Gender(this.displayName, this.apiValue);

  final String displayName;
  final String apiValue;

  static Gender? fromApi(String? value) {
    for (final Gender g in values) {
      if (g.apiValue == value) return g;
    }
    return null;
  }
}
