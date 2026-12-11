class AppReleaseSignal {
  const AppReleaseSignal.reconnected() : buildNumber = null;
  const AppReleaseSignal.published(this.buildNumber);
  final int? buildNumber;

  static AppReleaseSignal? parse(Object? data) {
    if (data is! Map || data['platform'] != 'windows' ||
        data['channel'] != 'stable') { return null; }
    final build = data['buildNumber'];
    if (build is! int || build <= 0 || build > 2147483647) return null;
    return AppReleaseSignal.published(build);
  }
}
