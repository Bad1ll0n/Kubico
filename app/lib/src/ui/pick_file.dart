import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import '../l10n/strings.dart';

/// Um ficheiro escolhido: uma fotografia ou um PDF.
typedef PickedFile = ({Uint8List bytes, String name, String mediaType});

/// Escolhe o ficheiro a enviar (substituível nos testes).
typedef FilePicker = Future<PickedFile?> Function(BuildContext context, {required bool pdf});

/// Pede a fotografia (câmara ou galeria) ou o PDF. Null se a pessoa desistir.
Future<PickedFile?> pickPhotoOrPdf(BuildContext context, {required bool pdf}) async {
  if (pdf) {
    const group = XTypeGroup(
      label: 'PDF',
      extensions: ['pdf'],
      mimeTypes: ['application/pdf'],
      uniformTypeIdentifiers: ['com.adobe.pdf'],
    );
    final file = await openFile(acceptedTypeGroups: [group]);
    if (file == null) return null;
    return (bytes: await file.readAsBytes(), name: file.name, mediaType: 'application/pdf');
  }

  final picker = ImagePicker();
  final source = picker.supportsImageSource(ImageSource.camera)
      ? await showModalBottomSheet<ImageSource>(
          context: context,
          showDragHandle: true,
          builder: (context) => SafeArea(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ListTile(
                  leading: const Icon(Icons.photo_camera_rounded),
                  title: Text('Tirar foto'.tr),
                  onTap: () => Navigator.pop(context, ImageSource.camera),
                ),
                ListTile(
                  leading: const Icon(Icons.photo_library_rounded),
                  title: Text('Escolher uma foto'.tr),
                  onTap: () => Navigator.pop(context, ImageSource.gallery),
                ),
              ],
            ),
          ),
        )
      : ImageSource.gallery;
  if (source == null) return null;
  // Reduzida para caber no limite (5 MB) e chegar mais depressa; o talão continua legível.
  final photo = await picker.pickImage(source: source, maxWidth: 2000, maxHeight: 2000, imageQuality: 85);
  if (photo == null) return null;
  final name = photo.name.toLowerCase();
  final mediaType = name.endsWith('.png')
      ? 'image/png'
      : name.endsWith('.webp')
      ? 'image/webp'
      : 'image/jpeg';
  return (bytes: await photo.readAsBytes(), name: photo.name, mediaType: mediaType);
}
