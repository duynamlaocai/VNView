import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../common.dart';
import '../../consts.dart';
import '../../models/platform_model.dart';

const _progressTag = 'app-update-progress';
final RxInt _progress = 0.obs;

bool get canCheckForAppUpdates => isAndroid && (kPlayBuild || kSiteUpdates);

Future<void> checkForAppUpdates() async {
  final reply = await platformFFI.invokeMethod(
      'update_check', kSiteUpdates && !kPlayBuild);
  final status = reply is Map ? reply['status'] : null;
  switch (status) {
    case 'latest':
      showToast(translate('You have the latest version.'));
      break;
    case 'available':
      _showInstallDialog(
          '${translate('A new version is available.')}\n${translate('Version: ')}${reply['version'] ?? ''}');
      break;
    case 'started':
    case 'store':
      break;
    default:
      showToast(
          translate('Could not check for updates. Please try again later.'));
  }
}

void onAppUpdateProgress(dynamic percent) {
  if (percent is int) _progress.value = percent;
}

void onAppUpdateDone(dynamic status) {
  gFFI.dialogManager.dismissByTag(_progressTag);
  if (status != 'installing') _showInstallFailed();
}

void _showInstallFailed() {
  showToast(translate(
      'The update could not be installed. Please try again later.'));
}

void _showInstallDialog(String text) {
  gFFI.dialogManager.show((setState, close, context) {
    void install() {
      close();
      _installAppUpdate();
    }

    return CustomAlertDialog(
      title: Text(translate('Check for updates')),
      content: Text(text),
      actions: [
        dialogButton('Not now', onPressed: close, isOutline: true),
        dialogButton('Install', onPressed: install),
      ],
      onSubmit: install,
      onCancel: close,
    );
  }, backDismiss: true);
}

void _showProgressDialog() {
  _progress.value = 0;
  gFFI.dialogManager.show((setState, close, context) {
    return CustomAlertDialog(
      title: Text(translate('Downloading update')),
      content: Obx(() => Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              LinearProgressIndicator(value: _progress.value / 100),
              const SizedBox(height: 8),
              Text('${_progress.value}%'),
            ],
          )),
      onCancel: close,
    );
  }, tag: _progressTag, backDismiss: true);
}

Future<void> _installAppUpdate() async {
  final status = await platformFFI.invokeMethod('update_install');
  switch (status) {
    case 'downloading':
      _showProgressDialog();
      break;
    case 'permission':
      _showInstallDialog(translate(
          'Turn on Install unknown apps for HopToDesk in Settings, then press Install again.'));
      break;
    case 'browser':
      break;
    default:
      _showInstallFailed();
  }
}
