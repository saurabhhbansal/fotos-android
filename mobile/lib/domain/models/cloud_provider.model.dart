/// The places a library can be backed up to, in the order they are shown and to be built (fotos#233). Only Drime can be
/// connected so far: the others are greyed out. Names, order and logos are the iPhone app's (`CloudProvider`).
enum CloudProvider {
  drime('Drime', 'drime.png'),
  pCloud('pCloud', 'pCloud.svg'),
  koofr('Koofr', 'koofr.png'),
  oneDrive('OneDrive', 'oneDrive.svg'),
  dropbox('Dropbox', 'dropbox.png'),
  googleDrive('Google Drive', 'googleDrive.png'),
  s3(null, null),
  usb(null, null);

  /// The company's name; null for what is no company's
  final String? brand;

  /// The mark, shown unchanged on white: the company's logo from its own brand files, or, for pCloud (written consent) and
  /// OneDrive (a licence), our own drawing in its colours (docs/app-store/README.md of the iPhone app). S3 and a USB drive
  /// have a symbol instead.
  final String? _logo;

  const CloudProvider(this.brand, this._logo);

  String? get logo => _logo == null ? null : 'assets/clouds/$_logo';

  bool get isAvailable => this == drime;

  /// A store rejects an app with things in it that don't work yet, so a build for one lists only what does.
  static List<CloudProvider> listed({required bool isStoreBuild}) =>
      isStoreBuild ? values.where((provider) => provider.isAvailable).toList() : values;
}
