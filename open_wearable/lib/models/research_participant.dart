/// Coded participant information for a research recording.
class ResearchParticipant {
  ResearchParticipant({required String id, required this.ageYears})
      : id = id.trim() {
    if (this.id.isEmpty) {
      throw ArgumentError('A participant ID is required.');
    }
    if (!isValidAge(ageYears)) {
      throw ArgumentError('Enter an age in completed years.');
    }
  }

  final String id;
  final int ageYears;

  static bool isValidAge(int? age) =>
      age != null && age >= 0 && estimateHrmax(age) > 0;

  static int estimateHrmax(int age) => 220 - age;
  int get estimatedHrmaxBpm => estimateHrmax(ageYears);

  Map<String, Object> toJson() => {
        'id': id,
        'age_years': ageYears,
        'estimated_hrmax_bpm': estimatedHrmaxBpm,
        'hrmax_formula': '220 - age_years',
      };
}
