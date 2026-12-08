import 'package:dash_chat_2/dash_chat_2.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/models/chat_model.dart';
import 'package:get/get.dart';
import 'package:provider/provider.dart';
import 'package:flutter_svg/flutter_svg.dart';
import '../../mobile/pages/home_page.dart';

enum ChatPageType {
  mobileMain,
  desktopCM,
}

class ChatPage extends StatelessWidget implements PageShape {
  late final ChatModel chatModel;
  final ChatPageType? type;

  ChatPage({ChatModel? chatModel, this.type}) {
    this.chatModel = chatModel ?? gFFI.chatModel;
  }

  @override
  final title = translate("Chat");

  @override
  final icon = unreadTopRightBuilder(gFFI.chatModel.mobileUnreadSum);

@override
final appBarActions = [
    PopupMenuButton<MessageKey>(
        tooltip: "",
        icon: unreadTopRightBuilder(gFFI.chatModel.mobileUnreadSum,
            icon: Icon(Icons.group)),
        itemBuilder: (context) {
          // only mobile need [appBarActions], just bind gFFI.chatModel
          final chatModel = gFFI.chatModel;
        if (chatModel.messages.isEmpty) {
          return [
            PopupMenuItem<MessageKey>(
              enabled: false, // Make it non-clickable
              child: Text(
                translate('No chats yet'),
                style: TextStyle(color: Colors.grey),
              ),
            ),
          ];
        }
          return chatModel.messages.entries.map((entry) {
            final key = entry.key;
            final user = entry.value.chatUser;
            final client = gFFI.serverModel.clients
                .firstWhereOrNull((e) => e.id == key.connId);
            final connected =
                gFFI.serverModel.clients.any((e) => e.id == key.connId);
            return PopupMenuItem<MessageKey>(
              child: Row(
                children: [
                  Icon(
                          key.isOut
                              ? Icons.call_made_rounded
                              : Icons.call_received_rounded,
                          color: MyTheme.accent)
                      .marginOnly(right: 6),
                  Text("${user.firstName}   ${user.id}"),
                  if (connected)
                    Container(
                      width: 10,
                      height: 10,
                      decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: Color.fromARGB(255, 46, 205, 139)),
                    ).marginSymmetric(horizontal: 2),
                  if (client != null)
                    unreadMessageCountBuilder(client.unreadChatMessageCount)
                        .marginOnly(left: 4)
                ],
              ),
              value: key,
            );
          }).toList();
        },
        onSelected: (key) {
          gFFI.chatModel.changeCurrentKey(key);
        })
];

  @override
  Widget build(BuildContext context) {
    return ChangeNotifierProvider.value(
      value: chatModel,
      child: Container(
        color: Theme.of(context).brightness == Brightness.dark
            ? const Color(0xFF1C1C1E)
            : const Color(0xFFF6F7FB),
        child: Consumer<ChatModel>(
          builder: (context, chatModel, child) {
            final readOnly = type == ChatPageType.mobileMain &&
                    (chatModel.currentKey.connId == ChatModel.clientModeID ||
                        gFFI.serverModel.clients.every((e) =>
                            e.id != chatModel.currentKey.connId ||
                            chatModel.currentUser == null)) ||
                type == ChatPageType.desktopCM &&
                    gFFI.serverModel.clients
                            .firstWhereOrNull(
                                (e) => e.id == chatModel.currentKey.connId)
                            ?.disconnected ==
                        true;
            return Stack(
              children: [
                LayoutBuilder(builder: (context, constraints) {

                  final hasMessages = chatModel
                          .messages[chatModel.currentKey]?.chatMessages
                          .isNotEmpty ??
                      false;

                  // Show empty state without input only when readOnly (no active session)
                  if (!hasMessages && readOnly) {
                    return Center(
                      child: CustomPaint(
                        painter: _CloudPainter(),
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(44, 26, 44, 50),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              SvgPicture.asset(
                                'assets/featured.svg',
                                height: 100,
                              ).paddingOnly(bottom: 10),
                              Text(
                                translate('Chat sessions will show here.'),
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  fontFamily: 'VNFont',
                                  fontWeight: FontWeight.w600,
                                  color: Colors.grey[600],
                                ),
                              ),
                              SizedBox(height: 8),
                              Text(
                                translate('Connect to a device to start chatting.'),
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  fontFamily: 'VNFont',
                                  fontWeight: FontWeight.w600,
                                  fontSize: 14,
                                  color: Colors.grey[600],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ).marginSymmetric(horizontal: 16);
                  }

                  final chat = DashChat(
                    onSend: chatModel.send,
                    currentUser: chatModel.me,
                    messages: chatModel
                            .messages[chatModel.currentKey]?.chatMessages ??
                        [],
                    readOnly: readOnly,
                    inputOptions: InputOptions(
                      focusNode: chatModel.inputNode,
                      textController: chatModel.textController,
                      inputTextStyle: TextStyle(
                          fontFamily: 'VNFont',
                          fontWeight: FontWeight.w600,
                          fontSize: 14,
                          color: Theme.of(context).textTheme.titleLarge?.color),
                      inputDecoration: InputDecoration(
                        isDense: true,
                        hintText: translate('Write a message'),
                        hintStyle: const TextStyle(
                          fontFamily: 'VNFont',
                          fontWeight: FontWeight.w600,
                        ),
                        filled: true,
                        fillColor: Theme.of(context).brightness == Brightness.dark
                            ? const Color(0xFF2C2C2E)
                            : Colors.white,
                        contentPadding: const EdgeInsets.symmetric(
                            horizontal: 14, vertical: 10),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(20.0),
                          borderSide: BorderSide(
                            color: Theme.of(context).brightness == Brightness.dark
                                ? Colors.white.withOpacity(0.12)
                                : Colors.black.withOpacity(0.08),
                            width: 1,
                          ),
                        ),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(20.0),
                          borderSide: BorderSide(
                            color: Theme.of(context).brightness == Brightness.dark
                                ? Colors.white.withOpacity(0.12)
                                : Colors.black.withOpacity(0.08),
                            width: 1,
                          ),
                        ),
                      ),
                      sendButtonBuilder: defaultSendButton(
                        padding:
                            EdgeInsets.symmetric(horizontal: 6, vertical: 0),
                        color: const Color(0xFF007AFF),
                        icon: Icons.arrow_upward_rounded,
                      ),
                    ),
                    messageOptions: MessageOptions(
                      showOtherUsersAvatar: false,
                      showOtherUsersName: false,
                      textColor: MyTheme.darkGray,
                      maxWidth: constraints.maxWidth * 0.72,
                      messageTextBuilder: (message, _, __) {
                        final isOwnMessage =
                            message.user.id == chatModel.me.id;
                        final isDark =
                            Theme.of(context).brightness == Brightness.dark;
                        final textColor = isOwnMessage
                            ? Colors.white
                            : (isDark
                                ? Colors.white
                                : const Color(0xFF111827));
                        final timeColor = isOwnMessage
                            ? Colors.white.withOpacity(0.78)
                            : (isDark
                                ? Colors.white60
                                : const Color(0xFF6B7280));
                        return Column(
                          crossAxisAlignment: isOwnMessage
                              ? CrossAxisAlignment.end
                              : CrossAxisAlignment.start,
                          children: <Widget>[
                            Text(
                              message.text,
                              style: TextStyle(
                                fontFamily: 'VNFont',
                                fontWeight: FontWeight.w600,
                                fontSize: 13.5,
                                color: textColor,
                              ),
                            ),
                            Text(
                              "${message.createdAt.hour}:${message.createdAt.minute.toString().padLeft(2, '0')}",
                              style: TextStyle(
                                fontFamily: 'VNFont',
                                fontWeight: FontWeight.w600,
                                color: timeColor,
                                fontSize: 9.5,
                              ),
                            ).marginOnly(top: 3),
                          ],
                        );
                      },
                      messageDecorationBuilder:
                          (message, previousMessage, nextMessage) {
                        final isOwnMessage =
                            message.user.id == chatModel.me.id;
                        final isDark =
                            Theme.of(context).brightness == Brightness.dark;
                        return defaultMessageDecoration(
                          color: isOwnMessage
                              ? const Color(0xFF007AFF)
                              : (isDark
                                  ? const Color(0xFF2C2C2E)
                                  : const Color(0xFFE5E5EA)),
                          borderTopLeft: 16,
                          borderTopRight: 16,
                          borderBottomRight: isOwnMessage ? 4 : 16,
                          borderBottomLeft: isOwnMessage ? 16 : 4,
                        );
                      },
                    ),
                  );
                  return Stack(
                    children: [
                      if (!hasMessages)
                        Positioned.fill(
                          bottom: 64,
                          child: Center(
                            child: Text(
                              'Nhập tin nhắn để bắt đầu trò chuyện...',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontFamily: 'VNFont',
                                fontWeight: FontWeight.w700,
                                fontSize: 13,
                                color: Colors.grey[700],
                              ),
                            ).paddingSymmetric(horizontal: 16),
                          ),
                        ),
                      SelectionArea(child: chat),
                    ],
                  );
                }),
              ],
            ).paddingOnly(bottom: 8);
          },
        ),
      ),
    );
  }
}

class _CloudPainter extends CustomPainter {
  static const _puffs = [
    [29.0, 25.0, 14.0],
    [50.0, 18.0, 18.0],
    [72.0, 24.0, 14.0],
    [13.0, 39.0, 13.0],
    [87.0, 40.0, 13.0],
    [19.0, 55.0, 11.0],
    [35.0, 60.0, 12.0],
    [52.0, 61.0, 11.0],
    [68.0, 60.0, 12.0],
    [83.0, 55.0, 11.0],
  ];

  @override
  void paint(Canvas canvas, Size size) {
    final sx = size.width / 100;
    final sy = size.height / 72;
    final cloud = Path()
      ..addRRect(RRect.fromLTRBXY(
          12 * sx, 22 * sy, 88 * sx, 56 * sy, 12 * sx, 12 * sy));
    for (final p in _puffs) {
      cloud.addOval(Rect.fromCenter(
          center: Offset(p[0] * sx, p[1] * sy),
          width: 2 * p[2] * sx,
          height: 2 * p[2] * sy));
    }
    canvas.drawPath(cloud, Paint()..color = Colors.white);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
