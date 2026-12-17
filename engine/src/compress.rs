use crate::gs;
use crate::settings::Settings;
use std::collections::HashSet;
use std::fs;
use std::io::Read;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::Mutex;
use std::time::{Duration, SystemTime};

/// Gain minimal (en %) pour remplacer l'original. En dessous, le fichier est considéré
/// comme déjà optimisé : on évite de ré-encoder ses images pour un gain négligeable.
const MIN_GAIN_PERCENT: u64 = 5;

#[derive(Debug, Clone, PartialEq)]
pub struct Outcome {
    pub original_size: u64,
    pub new_size: u64,
    /// Faux lorsque le fichier était déjà optimisé : l'original est alors laissé intact.
    pub replaced: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ErrorKind {
    NotPdf = 1,
    Password = 2,
    Failed = 3,
    Io = 4,
}

#[derive(Debug, Clone, PartialEq)]
pub struct Error {
    pub kind: ErrorKind,
    pub message: String,
}

fn err(kind: ErrorKind, message: impl Into<String>) -> Error {
    Error { kind, message: message.into() }
}

/// Facteur de quantification JPEG (QFactor) correspondant à une qualité de 1 à 100,
/// selon la même échelle que libjpeg : 50 → 1,0 ; 75 → 0,5 ; 90 → 0,2.
///
/// Ghostscript ignore un QFactor égal à 1,0 : il garde alors ses tables par défaut,
/// proches d'une qualité 75. La qualité 50 donnait donc des images plus lourdes
/// qu'une qualité 55. On renvoie 1,01 à la place, qui donne bien une qualité ≈ 50.
fn qfactor(quality: u32) -> f32 {
    let q = quality.clamp(1, 100) as f32;
    let scale = if q < 50.0 { 5000.0 / q } else { 200.0 - 2.0 * q };
    let qf = (scale / 100.0).max(0.05);
    if (qf - 1.0).abs() < 0.005 {
        1.01
    } else {
        qf
    }
}

/// Dossiers de ressources de la copie de Ghostscript embarquée dans l'application
/// (`Contents/Resources/gs`), dans l'ordre attendu par Ghostscript.
fn search_path(resource_dir: &Path) -> Option<String> {
    let parts: Vec<String> = ["Resource/Init", "lib", "Resource/Font", "iccprofiles", "fonts"]
        .iter()
        .map(|p| resource_dir.join(p))
        .filter(|p| p.is_dir())
        .map(|p| p.to_string_lossy().into_owned())
        .collect();
    (!parts.is_empty()).then(|| parts.join(":"))
}

fn gs_args(settings: &Settings, input: &Path, output: &Path, resource_dir: Option<&Path>) -> Vec<String> {
    let (dpi, quality) = settings.effective();
    let mono_dpi = (dpi * 2).max(300);
    let qf = qfactor(quality);
    let dict = format!("<< /QFactor {qf:.2} /Blend 1 /HSamples [2 1 1 2] /VSamples [2 1 1 2] >>");
    let mut args: Vec<String> = Vec::new();
    if let Some(path) = resource_dir.and_then(search_path) {
        args.push(format!("-I{path}"));
    }
    args.extend(
        [
            "-sDEVICE=pdfwrite",
            "-dCompatibilityLevel=1.6",
            "-dNOPAUSE",
            "-dBATCH",
            // Sans -dQUIET : Ghostscript annonce chaque page, ce qui donne l'avancement.
            "-dSAFER",
            "-dPDFSETTINGS=/ebook",
            "-dDetectDuplicateImages=true",
            "-dCompressFonts=true",
            "-dSubsetFonts=true",
            "-dPassThroughJPEGImages=false",
            "-dDownsampleColorImages=true",
            "-dDownsampleGrayImages=true",
            "-dDownsampleMonoImages=true",
            "-dColorImageDownsampleType=/Bicubic",
            "-dGrayImageDownsampleType=/Bicubic",
            // Par défaut (/ebook), Ghostscript ne réduit une image que si elle dépasse
            // 1,5 fois la résolution cible. Le niveau Léger (220 dpi) laissait ainsi
            // les scans à 300 dpi intacts. Avec 1,0, toute image plus fine est réduite.
            "-dColorImageDownsampleThreshold=1.0",
            "-dGrayImageDownsampleThreshold=1.0",
            "-dMonoImageDownsampleThreshold=1.0",
        ]
        .iter()
        .map(|s| s.to_string()),
    );
    args.push(format!("-dColorImageResolution={dpi}"));
    args.push(format!("-dGrayImageResolution={dpi}"));
    args.push(format!("-dMonoImageResolution={mono_dpi}"));
    args.push(format!("-sOutputFile={}", output.display()));
    // Qualité JPEG appliquée aux images que Ghostscript choisit d'encoder en JPEG.
    args.push("-c".into());
    args.push(format!("<< /ColorACSImageDict {dict} /GrayACSImageDict {dict} >> setdistillerparams"));
    args.push("-f".into());
    args.push(input.display().to_string());
    args
}

pub(crate) fn is_pdf(path: &Path) -> bool {
    let mut header = [0u8; 1024];
    let Ok(mut f) = fs::File::open(path) else { return false };
    let n = f.read(&mut header).unwrap_or(0);
    header[..n].windows(5).any(|w| w == b"%PDF-")
}

static COUNTER: AtomicU64 = AtomicU64::new(0);
const TEMP_PREFIX: &str = ".pdfcompress-";
const TEMP_SUFFIX: &str = ".tmp";

/// Nom court et de longueur fixe : un nom d'origine très long ne fait pas échouer l'écriture.
fn temp_path_for(path: &Path) -> PathBuf {
    let n = COUNTER.fetch_add(1, Ordering::Relaxed);
    path.with_file_name(format!("{TEMP_PREFIX}{}-{n}{TEMP_SUFFIX}", std::process::id()))
}

/// Supprime les fichiers temporaires laissés par une compression interrompue (plantage,
/// arrêt forcé). Seuls ceux de plus d'une heure sont visés, pour ne pas gêner une
/// compression en cours ; chaque dossier n'est examiné qu'une fois par lancement.
fn remove_stale_temp_files(dir: &Path) {
    static SWEPT: Mutex<Option<HashSet<PathBuf>>> = Mutex::new(None);
    let mut swept = SWEPT.lock().unwrap_or_else(|e| e.into_inner());
    if !swept.get_or_insert_with(HashSet::new).insert(dir.to_path_buf()) {
        return;
    }
    let Ok(entries) = fs::read_dir(dir) else { return };
    let limit = SystemTime::now() - Duration::from_secs(3600);
    for entry in entries.flatten() {
        let name = entry.file_name();
        let name = name.to_string_lossy();
        if !name.starts_with(TEMP_PREFIX) || !name.ends_with(TEMP_SUFFIX) {
            continue;
        }
        let old = entry.metadata().and_then(|m| m.modified()).is_ok_and(|t| t < limit);
        if old {
            let _ = fs::remove_file(entry.path());
        }
    }
}

/// Recopie sur le fichier compressé ce que le renommage ferait perdre : attributs étendus
/// (étiquettes et commentaires du Finder…), ACL, permissions et date de création.
/// Au mieux : un échec ici n'empêche pas la compression.
fn copy_metadata(from: &Path, to: &Path, meta: &fs::Metadata) {
    let _ = fs::set_permissions(to, meta.permissions());
    #[cfg(target_os = "macos")]
    {
        use std::ffi::{c_char, c_int, c_void, CString};
        use std::os::macos::fs::FileTimesExt;
        use std::os::unix::ffi::OsStrExt;
        extern "C" {
            fn copyfile(from: *const c_char, to: *const c_char, state: *mut c_void, flags: u32) -> c_int;
        }
        const COPYFILE_ACL: u32 = 1 << 0;
        const COPYFILE_XATTR: u32 = 1 << 2;
        if let (Ok(f), Ok(t)) = (CString::new(from.as_os_str().as_bytes()), CString::new(to.as_os_str().as_bytes())) {
            unsafe { copyfile(f.as_ptr(), t.as_ptr(), std::ptr::null_mut(), COPYFILE_ACL | COPYFILE_XATTR) };
        }
        if let (Ok(created), Ok(file)) = (meta.created(), fs::File::options().write(true).open(to)) {
            let _ = file.set_times(fs::FileTimes::new().set_created(created));
        }
    }
    #[cfg(not(target_os = "macos"))]
    let _ = from;
}

/// Avancement annoncé par Ghostscript : « Processing pages 1 through 12. » puis « Page 3 ».
#[derive(Debug, Default)]
struct PageProgress {
    first: u32,
    total: u32,
}

impl PageProgress {
    /// Lit une ligne de Ghostscript ; renvoie la page en cours (à partir de 1) et le total
    /// lorsque la ligne est une annonce d'avancement, `None` sinon.
    fn read(&mut self, line: &str) -> Option<(u32, u32)> {
        let line = line.trim();
        if let Some(rest) = line.strip_prefix("Processing pages ") {
            let mut numbers = rest.trim_end_matches('.').split(" through ").map(|n| n.trim().parse::<u32>());
            if let (Some(Ok(first)), Some(Ok(last))) = (numbers.next(), numbers.next()) {
                self.first = first;
                self.total = last.saturating_sub(first) + 1;
                return Some((0, self.total));
            }
            return None;
        }
        let page: u32 = line.strip_prefix("Page ")?.parse().ok()?;
        let current = page.saturating_sub(self.first.max(1)) + 1;
        Some((current, self.total.max(current)))
    }
}

/// Force l'écriture physique du fichier sur le disque (F_FULLFSYNC sur macOS) : après une
/// coupure de courant, le remplaçant n'est jamais un fichier vide ou incomplet.
fn flush_to_disk(path: &Path) -> std::io::Result<()> {
    fs::File::open(path)?.sync_all()
}

/// Vrai si le fichier a changé (taille ou date de modification) depuis `before`.
fn changed_since(path: &Path, before: &fs::Metadata) -> bool {
    match fs::metadata(path) {
        Ok(now) => now.len() != before.len() || now.modified().ok() != before.modified().ok(),
        Err(_) => true,
    }
}

/// Dernière ligne utile des messages de Ghostscript, pour préciser une erreur.
fn last_line(log: &str) -> Option<String> {
    let line = log.lines().map(str::trim).rfind(|l| !l.is_empty())?;
    Some(line.chars().take(200).collect())
}

/// Compresse le fichier et remplace l'original uniquement si le résultat est nettement
/// plus léger (`MIN_GAIN_PERCENT`). Le résultat est d'abord écrit dans un fichier temporaire
/// du même dossier, puis substitué par un renommage atomique : l'original n'est jamais
/// laissé à moitié écrit. Le remplaçant est écrit physiquement sur le disque avant l'échange,
/// et l'original n'est pas remplacé s'il a changé pendant la compression. Un lien symbolique est suivi : c'est sa cible qui est compressée.
pub fn compress_in_place(path: &Path, settings: &Settings, resource_dir: Option<&Path>) -> Result<Outcome, Error> {
    compress_in_place_with_progress(path, settings, resource_dir, None)
}

/// Comme `compress_in_place`, en signalant l'avancement à `progress(page, total)`.
/// `total` vaut 0 tant que Ghostscript n'a pas annoncé le nombre de pages.
pub fn compress_in_place_with_progress(
    path: &Path,
    settings: &Settings,
    resource_dir: Option<&Path>,
    mut progress: Option<&mut dyn FnMut(u32, u32)>,
) -> Result<Outcome, Error> {
    let path = &fs::canonicalize(path).map_err(|e| err(ErrorKind::Io, format!("Fichier inaccessible : {e}")))?;
    let meta = fs::metadata(path).map_err(|e| err(ErrorKind::Io, format!("Fichier inaccessible : {e}")))?;
    if !meta.is_file() || !is_pdf(path) {
        return Err(err(ErrorKind::NotPdf, "Ce fichier n'est pas un PDF."));
    }
    let original_size = meta.len();
    if let Some(dir) = path.parent() {
        remove_stale_temp_files(dir);
    }
    let tmp = temp_path_for(path);
    // Création préalable : un dossier en lecture seule est signalé comme tel, et non comme
    // un PDF endommagé.
    fs::File::create(&tmp).map_err(|e| err(ErrorKind::Io, format!("Écriture impossible dans le dossier : {e}")))?;

    let result = (|| {
        // Sur un PDF chiffré ou illisible, Ghostscript peut réussir en produisant un PDF
        // sans page : ses messages sont donc vérifiés même en cas de succès.
        let mut pages = PageProgress::default();
        let mut on_line = |line: &str| match pages.read(line) {
            Some((page, total)) => {
                if let Some(report) = progress.as_mut() {
                    report(page, total);
                }
                true
            }
            None => false,
        };
        let (ok, log) = match gs::run_with_lines(&gs_args(settings, path, &tmp, resource_dir), Some(&mut on_line)) {
            Ok(log) => (true, log),
            Err(log) => (false, log),
        };
        let lower = log.to_lowercase();
        if lower.contains("password") {
            return Err(err(ErrorKind::Password, "PDF protégé par mot de passe."));
        }
        if !ok || lower.contains("no pages will be processed") {
            let mut message = "Échec de la compression (PDF peut-être endommagé).".to_string();
            if let Some(detail) = last_line(&log) {
                message.push_str(&format!(" Détail : {detail}"));
            }
            return Err(err(ErrorKind::Failed, message));
        }
        let new_size = fs::metadata(&tmp).map_err(|e| err(ErrorKind::Io, e.to_string()))?.len();
        if new_size == 0 || !is_pdf(&tmp) {
            return Err(err(ErrorKind::Failed, "Ghostscript a produit un fichier invalide."));
        }
        if new_size * 100 > original_size * (100 - MIN_GAIN_PERCENT) {
            return Ok(Outcome {
                original_size,
                new_size: original_size,
                replaced: false,
            });
        }
        copy_metadata(path, &tmp, &meta);
        flush_to_disk(&tmp).map_err(|e| err(ErrorKind::Io, format!("Écriture sur le disque impossible : {e}")))?;
        // Un fichier modifié entre-temps (par une autre app) n'est pas écrasé.
        if changed_since(path, &meta) {
            return Err(err(ErrorKind::Io, "Le fichier a été modifié pendant la compression : il n'a pas été remplacé."));
        }
        fs::rename(&tmp, path).map_err(|e| err(ErrorKind::Io, format!("Remplacement impossible : {e}")))?;
        // Rend le renommage lui-même durable (au mieux).
        if let Some(dir) = path.parent() {
            let _ = flush_to_disk(dir);
        }
        Ok(Outcome {
            original_size,
            new_size,
            replaced: true,
        })
    })();

    let _ = fs::remove_file(&tmp);
    result
}

#[cfg(test)]
mod tests {
    use super::*;

    /// PDF de test (image non compressée, donc très allégeable) dans un dossier neuf.
    fn sample_pdf(dir_name: &str, file_name: &str) -> (PathBuf, PathBuf) {
        let dir = std::env::temp_dir().join(format!("{dir_name}-{}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();
        let pdf = dir.join(file_name);
        let ps = Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/sample.ps");
        gs::run(&[
            "-sDEVICE=pdfwrite".into(),
            "-dNOPAUSE".into(),
            "-dBATCH".into(),
            "-dQUIET".into(),
            "-dAutoFilterColorImages=false".into(),
            "-dColorImageFilter=/FlateEncode".into(),
            format!("-sOutputFile={}", pdf.display()),
            ps.display().to_string(),
        ])
        .unwrap();
        (dir, pdf)
    }

    #[test]
    fn follows_symlink_and_keeps_it() {
        let (dir, pdf) = sample_pdf("pdfcompress-link", "cible.pdf");
        let link = dir.join("lien.pdf");
        std::os::unix::fs::symlink(&pdf, &link).unwrap();
        let before = fs::metadata(&pdf).unwrap().len();
        let outcome = compress_in_place(&link, &Settings::default(), None).unwrap();
        assert!(outcome.replaced);
        assert!(fs::symlink_metadata(&link).unwrap().file_type().is_symlink());
        assert!(fs::metadata(&pdf).unwrap().len() < before);
        fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn handles_very_long_file_names() {
        let name = format!("{}.pdf", "n".repeat(240));
        let (dir, pdf) = sample_pdf("pdfcompress-long", &name);
        assert!(compress_in_place(&pdf, &Settings::default(), None).unwrap().replaced);
        fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn removes_stale_temp_files_only() {
        let (dir, pdf) = sample_pdf("pdfcompress-stale", "doc.pdf");
        let stale = dir.join(".pdfcompress-1-0.tmp");
        let recent = dir.join(".pdfcompress-2-0.tmp");
        fs::write(&stale, b"x").unwrap();
        fs::write(&recent, b"x").unwrap();
        let old = SystemTime::now() - Duration::from_secs(2 * 3600);
        fs::File::options().write(true).open(&stale).unwrap().set_modified(old).unwrap();
        compress_in_place(&pdf, &Settings::default(), None).unwrap();
        assert!(!stale.exists());
        assert!(recent.exists());
        fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn reports_read_only_folder() {
        use std::os::unix::fs::PermissionsExt;
        let (dir, pdf) = sample_pdf("pdfcompress-ro", "doc.pdf");
        fs::set_permissions(&dir, fs::Permissions::from_mode(0o555)).unwrap();
        // L'administrateur (root) écrit malgré les permissions : rien à vérifier alors.
        if fs::File::create(dir.join("essai")).is_err() {
            let e = compress_in_place(&pdf, &Settings::default(), None).unwrap_err();
            assert_eq!(e.kind, ErrorKind::Io);
            assert!(e.message.contains("dossier"), "{}", e.message);
        }
        fs::set_permissions(&dir, fs::Permissions::from_mode(0o755)).unwrap();
        fs::remove_dir_all(&dir).unwrap();
    }

    #[cfg(target_os = "macos")]
    #[test]
    fn keeps_finder_metadata() {
        use std::ffi::{c_char, c_int, c_void, CString};
        use std::os::macos::fs::MetadataExt;
        use std::os::unix::ffi::OsStrExt;
        extern "C" {
            fn setxattr(path: *const c_char, name: *const c_char, value: *const c_void, size: usize, position: u32, options: c_int) -> c_int;
            fn getxattr(path: *const c_char, name: *const c_char, value: *mut c_void, size: usize, position: u32, options: c_int) -> isize;
        }
        let (dir, pdf) = sample_pdf("pdfcompress-meta", "étiqueté.pdf");
        let c_path = CString::new(pdf.as_os_str().as_bytes()).unwrap();
        let name = CString::new("com.apple.metadata:kMDItemFinderComment").unwrap();
        let value = b"commentaire";
        assert_eq!(unsafe { setxattr(c_path.as_ptr(), name.as_ptr(), value.as_ptr().cast(), value.len(), 0, 0) }, 0);
        let created = fs::metadata(&pdf).unwrap().st_birthtime();
        std::thread::sleep(Duration::from_millis(1100));

        assert!(compress_in_place(&pdf, &Settings::default(), None).unwrap().replaced);
        let mut buf = [0u8; 64];
        let n = unsafe { getxattr(c_path.as_ptr(), name.as_ptr(), buf.as_mut_ptr().cast(), buf.len(), 0, 0) };
        assert_eq!(&buf[..n.max(0) as usize], value);
        assert_eq!(fs::metadata(&pdf).unwrap().st_birthtime(), created);
        fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn reports_progress_page_by_page() {
        let (dir, pdf) = sample_pdf("pdfcompress-progress", "pages.pdf");
        let mut seen: Vec<(u32, u32)> = Vec::new();
        let mut report = |page: u32, total: u32| seen.push((page, total));
        compress_in_place_with_progress(&pdf, &Settings::default(), None, Some(&mut report)).unwrap();
        assert_eq!(seen.first(), Some(&(0, 1)), "{seen:?}");
        assert_eq!(seen.last(), Some(&(1, 1)), "{seen:?}");
        fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn reads_ghostscript_progress_lines() {
        let mut p = PageProgress::default();
        assert_eq!(p.read("Processing pages 3 through 12."), Some((0, 10)));
        assert_eq!(p.read("Page 3"), Some((1, 10)));
        assert_eq!(p.read("Page 12"), Some((10, 10)));
        assert_eq!(p.read("Loading font Helvetica"), None);
        assert_eq!(p.read("Page de garde"), None);
    }

    #[test]
    fn detects_file_changed_during_compression() {
        let f = std::env::temp_dir().join(format!("pdfcompress-changed-{}.pdf", std::process::id()));
        fs::write(&f, b"%PDF-1.4 a").unwrap();
        let before = fs::metadata(&f).unwrap();
        assert!(!changed_since(&f, &before));
        fs::write(&f, b"%PDF-1.4 ab").unwrap();
        assert!(changed_since(&f, &before));
        fs::remove_file(&f).unwrap();
    }

    #[test]
    fn qfactor_follows_libjpeg_scale() {
        // 1,0 exactement est ignoré par Ghostscript : on doit obtenir une valeur voisine.
        assert!((qfactor(50) - 1.01).abs() < 1e-6);
        assert!(qfactor(50) > qfactor(55) && qfactor(50) < qfactor(45));
        assert!((qfactor(75) - 0.5).abs() < 1e-6);
        assert!(qfactor(95) < qfactor(70));
    }

    #[test]
    fn downsamples_every_image_above_target() {
        let args = gs_args(&Settings::default(), Path::new("in.pdf"), Path::new("out.pdf"), None);
        for kind in ["Color", "Gray", "Mono"] {
            assert!(args.contains(&format!("-d{kind}ImageDownsampleThreshold=1.0")));
        }
    }

    #[test]
    fn version_is_reported() {
        let v = gs::version().expect("version de libgs");
        assert!(v.starts_with(char::is_numeric), "{v}");
    }

    #[test]
    fn compresses_sample_in_place() {
        let dir = std::env::temp_dir().join(format!("pdfcompress-test-{}", std::process::id()));
        fs::create_dir_all(&dir).unwrap();
        let pdf = dir.join("échantillon à compresser.pdf");
        let ps = Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/sample.ps");
        gs::run(&[
            "-sDEVICE=pdfwrite".into(),
            "-dNOPAUSE".into(),
            "-dBATCH".into(),
            "-dQUIET".into(),
            "-dAutoFilterColorImages=false".into(),
            "-dColorImageFilter=/FlateEncode".into(),
            format!("-sOutputFile={}", pdf.display()),
            ps.display().to_string(),
        ])
        .unwrap();

        let before = fs::metadata(&pdf).unwrap().len();
        let outcome = compress_in_place(&pdf, &Settings::default(), None).unwrap();
        assert!(outcome.replaced);
        assert_eq!(outcome.original_size, before);
        assert_eq!(fs::metadata(&pdf).unwrap().len(), outcome.new_size);
        assert!(outcome.new_size < before / 2, "{} -> {}", before, outcome.new_size);
        assert!(is_pdf(&pdf));

        // Un second passage ne gagne presque rien : le fichier doit rester intact,
        // sans nouveau ré-encodage de ses images.
        let content = fs::read(&pdf).unwrap();
        let again = compress_in_place(&pdf, &Settings::default(), None).unwrap();
        assert!(!again.replaced);
        assert_eq!(fs::read(&pdf).unwrap(), content);

        // Aucun fichier temporaire ne doit subsister.
        let leftovers: Vec<_> = fs::read_dir(&dir)
            .unwrap()
            .flatten()
            .filter(|e| e.file_name().to_string_lossy().ends_with(".tmp"))
            .collect();
        assert!(leftovers.is_empty());
        fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn reports_password_protected_pdf() {
        let dir = std::env::temp_dir().join(format!("pdfcompress-pw-{}", std::process::id()));
        fs::create_dir_all(&dir).unwrap();
        let pdf = dir.join("protégé.pdf");
        let ps = Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/sample.ps");
        gs::run(&[
            "-sDEVICE=pdfwrite".into(),
            "-dNOPAUSE".into(),
            "-dBATCH".into(),
            "-dQUIET".into(),
            "-sOwnerPassword=proprietaire".into(),
            "-sUserPassword=secret".into(),
            format!("-sOutputFile={}", pdf.display()),
            ps.display().to_string(),
        ])
        .unwrap();
        let content = fs::read(&pdf).unwrap();
        let e = compress_in_place(&pdf, &Settings::default(), None).unwrap_err();
        assert_eq!(e.kind, ErrorKind::Password);
        assert_eq!(fs::read(&pdf).unwrap(), content);
        fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn rejects_non_pdf() {
        let f = std::env::temp_dir().join(format!("pdfcompress-notpdf-{}.pdf", std::process::id()));
        fs::write(&f, b"bonjour").unwrap();
        let e = compress_in_place(&f, &Settings::default(), None).unwrap_err();
        assert_eq!(e.kind, ErrorKind::NotPdf);
        assert_eq!(fs::read(&f).unwrap(), b"bonjour");
        fs::remove_file(&f).unwrap();
    }

    #[test]
    fn reports_damaged_pdf_without_touching_it() {
        let f = std::env::temp_dir().join(format!("pdfcompress-damaged-{}.pdf", std::process::id()));
        let content = b"%PDF-1.4\n1 0 obj << /Type /Catalog >> garbage".to_vec();
        fs::write(&f, &content).unwrap();
        // Ghostscript peut échouer ou produire un fichier vide : dans tous les cas l'original reste intact.
        let _ = compress_in_place(&f, &Settings::default(), None);
        assert_eq!(fs::read(&f).unwrap(), content);
        fs::remove_file(&f).unwrap();
    }
}
