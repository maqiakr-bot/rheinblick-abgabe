<?php
require_once __DIR__ . '/wp-load.php';

nocache_headers();

if (!is_user_logged_in()) {
    auth_redirect();
    exit;
}

$base = realpath(WP_CONTENT_DIR . '/uploads');
$request = parse_url($_SERVER['REQUEST_URI'], PHP_URL_PATH);
$prefix = '/wp-content/uploads/';

if (strpos($request, $prefix) !== 0) {
    http_response_code(404);
    exit;
}

$file = realpath($base . '/' . rawurldecode(
    substr($request, strlen($prefix))
));

if (!$file || strpos($file, $base . DIRECTORY_SEPARATOR) !== 0
    || !is_file($file)) {
    http_response_code(404);
    exit;
}

$allowed = [
    'pdf' => 'application/pdf',
    'jpg' => 'image/jpeg',
    'jpeg' => 'image/jpeg',
    'png' => 'image/png',
    'gif' => 'image/gif',
    'webp' => 'image/webp'
];

$ext = strtolower(pathinfo($file, PATHINFO_EXTENSION));

if (!isset($allowed[$ext])) {
    http_response_code(403);
    exit;
}

header('X-Content-Type-Options: nosniff');
header('Content-Type: ' . $allowed[$ext]);
header('Content-Length: ' . filesize($file));
readfile($file);
exit;
