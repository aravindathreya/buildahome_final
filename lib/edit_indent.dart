import 'package:buildAhome/widgets/material_units.dart';
import 'package:flutter/material.dart';
import 'app_theme.dart';
import 'package:flutter/rendering.dart';
import 'package:http/http.dart' as http;
import 'indents_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';
import "ShowAlert.dart";
import 'projects.dart';
import 'main.dart';
import 'utilities/styles.dart';
import 'widgets/material.dart';
import 'widgets/material_units.dart';
import 'package:intl/intl.dart';
import 'dart:async';
import 'dart:convert';

String indentCreationComment(dynamic indent) {
  if (indent is! Map) return '';
  for (final key in [
    'reason_comment',
    'reason_task_comment',
    'comment',
    'indent_comment',
    'note',
    'comments',
    'reason',
  ]) {
    final value = _indentCommentText(indent[key]);
    if (value.isNotEmpty) return value;
  }
  return '';
}

String indentPcApcComment(dynamic indent) {
  if (indent is! Map) return '';
  for (final key in [
    'pc_apc_comment',
    'pc_apc_ph_comment',
    'reviewer_comment',
    'approval_comment',
  ]) {
    final value = _indentCommentText(indent[key]);
    if (value.isNotEmpty) return value;
  }
  return '';
}

bool indentCreatedBySiteEngineer(dynamic indent) {
  if (indent is! Map) return false;
  for (final key in [
    'created_by_site_engineer',
    'is_created_by_site_engineer',
  ]) {
    final value = indent[key];
    if (value == true || value == 1 || value == '1' || value == 'true') {
      return true;
    }
  }
  for (final key in [
    'created_by_role',
    'created_by_user_role',
    'creator_role',
    'created_by_user_type',
  ]) {
    if (_isSiteEngineerRole(indent[key]?.toString())) return true;
  }
  return false;
}

String indentCreationCommentHeading(dynamic indent) {
  return indentCreatedBySiteEngineer(indent)
      ? 'Site Engineer comment'
      : 'PC/APC comment';
}

String indentCreationCommentHint(dynamic indent) {
  return indentCreatedBySiteEngineer(indent)
      ? 'No Site Engineer comment added during creation'
      : 'No PC/APC comment added during creation';
}

bool _isSiteEngineerRole(String? role) {
  final normalized = role?.trim().toLowerCase().replaceAll('-', ' ') ?? '';
  return normalized == 'site engineer';
}

String _indentCommentText(dynamic raw) {
  if (raw == null) return '';
  if (raw is String) {
    final text = raw.trim();
    if (text.isEmpty || text == 'null' || text == '[]' || text == '{}') {
      return '';
    }
    return text;
  }
  if (raw is Map) {
    for (final key in ['reason_comment', 'comment', 'text', 'note', 'message']) {
      final value = raw[key]?.toString().trim() ?? '';
      if (value.isNotEmpty && value != 'null') return value;
    }
    return '';
  }
  if (raw is List) {
    return raw
        .map(_indentCommentText)
        .where((value) => value.isNotEmpty)
        .join('\n');
  }
  return raw.toString().trim();
}

class EditIndentLayout extends StatelessWidget {
  final indent;
  EditIndentLayout(this.indent);

  @override
  Widget build(BuildContext context) {
    final appTitle = 'buildAhome';
    final GlobalKey<ScaffoldState> _scaffoldKey =
        new GlobalKey<ScaffoldState>();
    return MaterialApp(
      title: appTitle,
      theme: AppTheme.getDarkTheme(),
      home: Scaffold(
        key: _scaffoldKey, // ADD THIS LINE
        backgroundColor: AppTheme.darkBackgroundSecondary,
        appBar: AppBar(
          automaticallyImplyLeading: true,
          title: Text(appTitle),
          leading: new IconButton(
              icon: new Icon(Icons.chevron_left),
              onPressed: () => {Navigator.pop(context)}),
          backgroundColor: AppTheme.darkBackgroundSecondary,
          foregroundColor: AppTheme.darkTextPrimary,
          elevation: 0,
          iconTheme: IconThemeData(color: AppTheme.darkTextPrimary),
          titleTextStyle: TextStyle(color: AppTheme.darkTextPrimary, fontSize: 18, fontWeight: FontWeight.w800),
        ),

        body: EditIndent(
          this.indent,
          // Close this screen and hand the saved values back to the list that opened it.
          onFinished: (result) => Navigator.of(context).pop(result),
        ),
      ),
    );
  }
}

class EditIndent extends StatefulWidget {
  var indent;
  final void Function(dynamic result)? onFinished;
  EditIndent(this.indent, {this.onFinished});

  @override
  EditIndentState createState() {
    return EditIndentState(this.indent);
  }
}

class EditIndentState extends State<EditIndent> {
  var indent;
  EditIndentState(this.indent);

  var user_id;
  var current_user_name;
  var projectName = 'Select project';
  var projectId;
  var material = 'Select material';
  var unit = 'Unit';
  var quantityTextController = new TextEditingController();
  var purposeTextController = new TextEditingController();
  var commentTextController = new TextEditingController();
  var pcApcCommentTextController = new TextEditingController();
  bool _createdBySiteEngineer = false;

  @override
  void initState() {
    super.initState();
    call();
  }

  @override
  void dispose() {
    quantityTextController.dispose();
    purposeTextController.dispose();
    commentTextController.dispose();
    pcApcCommentTextController.dispose();
    super.dispose();
  }

  call() async {
    SharedPreferences prefs = await SharedPreferences.getInstance();
    user_id = prefs.getString('user_id');
    current_user_name = prefs.get('username');
    setState(() {
      projectId = this.indent['project_id'];
      projectName = this.indent['project_name'];
      material = this.indent['material'];
      quantityTextController.text = this.indent['quantity']?.toString() ?? '';
      purposeTextController.text = this.indent['purpose']?.toString() ?? '';
      commentTextController.text = indentCreationComment(this.indent);
      pcApcCommentTextController.text = indentPcApcComment(this.indent);
      _createdBySiteEngineer = indentCreatedBySiteEngineer(this.indent);
      unit = this.indent['unit'];
    });
  }

  Widget _fieldHeading(String title) {
    return Container(
      alignment: Alignment.centerLeft,
      margin: const EdgeInsets.fromLTRB(10, 14, 10, 6),
      child: Text(
        title,
        style: TextStyle(
          fontSize: 16,
          fontWeight: FontWeight.w800,
          color: AppTheme.darkTextPrimary,
        ),
      ),
    );
  }

  Widget _headedTextField({
    required String heading,
    required TextEditingController controller,
    required String hintText,
    bool readOnly = false,
    bool compact = false,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _fieldHeading(heading),
        Container(
          alignment: Alignment.topLeft,
          margin: const EdgeInsets.fromLTRB(10, 0, 10, 4),
          child: TextFormField(
            autocorrect: true,
            controller: controller,
            readOnly: readOnly,
            keyboardType: TextInputType.multiline,
            textCapitalization: TextCapitalization.sentences,
            minLines: compact ? 1 : null,
            maxLines: compact ? (readOnly ? 6 : 8) : 4,
            style: const TextStyle(fontSize: 18),
            decoration: InputDecoration(
              isDense: compact,
              contentPadding: compact
                  ? const EdgeInsets.symmetric(horizontal: 12, vertical: 10)
                  : null,
              focusColor: Colors.black,
              floatingLabelBehavior: FloatingLabelBehavior.never,
              errorBorder: OutlineInputBorder(
                borderSide: BorderSide(color: Colors.grey[600]!, width: 1.0),
              ),
              focusedBorder: OutlineInputBorder(
                borderSide: BorderSide(color: Colors.grey[600]!, width: 1.0),
              ),
              enabledBorder: OutlineInputBorder(
                borderSide: BorderSide(color: Colors.grey[300]!, width: 1.0),
              ),
              filled: true,
              hintText: hintText,
              alignLabelWithHint: true,
              fillColor: AppTheme.darkBackgroundPrimaryLight,
            ),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListView(
      children: [
        Container(
            margin: EdgeInsets.symmetric(horizontal: 10, vertical: 20),
            child: Text('Edit indent', style: get_header_text_style())),
        InkWell(
          child: Container(
            width: MediaQuery.of(context).size.width,
            padding: EdgeInsets.all(10),
            margin: EdgeInsets.all(10),
            decoration: get_button_decoration(),
            child: Text(projectName, style: get_button_text_style()),
          ),
          onTap: () async {
            //Get the project name to which the user wants to upload
            var projectDetails = await showDialog(
                context: context,
                builder: (BuildContext context) {
                  return ProjectsModal(user_id);
                });
            setState(() {
              projectName = projectDetails.split("|")[0];
              projectId = projectDetails.split("|")[1];
            });
          },
        ),
        InkWell(
          child: Container(
            padding: EdgeInsets.all(10),
            margin: EdgeInsets.only(top: 10, bottom: 10, left: 10),
            decoration: get_button_decoration(),
            child: Text(material, style: get_button_text_style()),
          ),
          onTap: () async {
            //Get the project name to which the user wants to upload
            var materialDetails = await showDialog(
                context: context,
                builder: (BuildContext context) {
                  return Materials();
                });
            setState(() {
              material = materialDetails;
            });
          },
        ),
        Container(
            child: Row(
          children: [
            Container(
                margin: EdgeInsets.only(left: 10),
                width: (MediaQuery.of(context).size.width * .7) - 20,
                child: TextFormField(
                  controller: quantityTextController,
                  keyboardType: TextInputType.numberWithOptions(),
                  decoration: InputDecoration(
                    contentPadding:
                        EdgeInsets.symmetric(vertical: 5, horizontal: 10),
                    border: OutlineInputBorder(),
                    floatingLabelBehavior: FloatingLabelBehavior.never,
                    fillColor: AppTheme.darkBackgroundPrimaryLight,
                    focusColor: Colors.white,
                    filled: true,
                    errorBorder: OutlineInputBorder(
                      borderSide:
                          BorderSide(color: Colors.grey[600]!, width: 1.0),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderSide:
                          BorderSide(color: Colors.grey[600]!, width: 1.0),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderSide:
                          BorderSide(color: Colors.grey[300]!, width: 1.0),
                    ),
                    hintText: "Quantity",
                    alignLabelWithHint: true,
                    labelText: "Quantity",
                  ),
                )),
            InkWell(
              child: Container(
                width: (MediaQuery.of(context).size.width * .3) - 10,
                padding: EdgeInsets.all(10),
                margin: EdgeInsets.all(10),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                    color: Colors.grey[300]!,
                    border: Border.all(color: Colors.grey[300]!, width: 1.5)),
                child: Text(unit, style: get_button_text_style()),
              ),
              onTap: () async {
                //Get the project name to which the user wants to upload
                var unitDetails = await showDialog(
                    context: context,
                    builder: (BuildContext context) {
                      return MaterialUnits();
                    });
                setState(() {
                  unit = unitDetails;
                });
              },
            ),
          ],
        )),
        _headedTextField(
          heading: 'Purpose',
          controller: purposeTextController,
          hintText: 'Purpose for indent',
          compact: true,
        ),
        _headedTextField(
          heading: indentCreationCommentHeading(indent),
          controller: commentTextController,
          hintText: indentCreationCommentHint(indent),
          readOnly: true,
          compact: true,
        ),
        if (_createdBySiteEngineer)
          _headedTextField(
            heading: 'PC/APC review comment',
            controller: pcApcCommentTextController,
            hintText: 'Add a PC/APC review comment',
            compact: true,
          ),
        InkWell(
          child: Container(
            alignment: Alignment.center,
            padding: EdgeInsets.all(8),
            margin: EdgeInsets.all(10),
            decoration: BoxDecoration(
              boxShadow: [
                new BoxShadow(
                  color: Colors.grey[600]!,
                  blurRadius: 5,
                  spreadRadius: 1,
                )
              ],
              gradient: LinearGradient(
                // Where the linear gradient begins and ends
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,

                // Add one stop for each color. Stops should increase from 0 to 1
                stops: [0.2, 0.5, 0.8],
                colors: [
                  // Colors are easy thanks to Flutter's Colors class.

                  //Colors.blue,
                  AppTheme.darkTextPrimary,
                  AppTheme.navySoft,
                  //AppTheme.navySoft,
                  AppTheme.darkTextPrimary,
                ],
              ),
              border: Border.all(color: Colors.black, width: 1),
              borderRadius: BorderRadius.all(Radius.circular(5)),
            ),
            child: Text(
              "Approve",
              style: TextStyle(
                  fontSize: 18,
                  color: Colors.white,
                  fontWeight: FontWeight.bold),
            ),
          ),
          onTap: () async {
            showDialog(
                barrierDismissible: false,
                context: context,
                builder: (BuildContext context) {
                  return ShowAlert(
                      "Hang in there. We're adding this user to our records",
                      true);
                });

            DateTime now = DateTime.now();
            String formattedDate = DateFormat('EEEE d MMMM H:m').format(now);

            var url =
                'https://office.buildahome.in/API/edit_and_approve_indent';
            final body = <String, String>{
              'indent_id': this.indent['id'].toString(),
              'project_id': projectId.toString(),
              'material': material,
              'quantity': quantityTextController.text,
              'unit': unit,
              'purpose': purposeTextController.text,
              'reason_comment': commentTextController.text.trim(),
              'user_id': user_id.toString(),
              'acted_by_user': user_id.toString(),
              'notification_body':
                  '${quantityTextController.text} ${unit} ${material} Indent for project ${projectName} has been edited and approved by ${current_user_name}',
              'timestamp': formattedDate,
            };
            if (_createdBySiteEngineer) {
              body['pc_apc_comment'] =
                  pcApcCommentTextController.text.trim();
            }
            var response = await http.post(Uri.parse(url), body: body);
            var responseBody = jsonDecode(response.body);
            if (responseBody['message'] == 'failure') {
              Navigator.of(context, rootNavigator: true).pop();
              showDialog(
                  context: context,
                  builder: (BuildContext context) {
                    return ShowAlert(
                        "Indent failed. " + responseBody['reason'], false);
                  });
              return;
            }

            Navigator.of(context, rootNavigator: true).pop();
            final rootNavigator = Navigator.of(context, rootNavigator: true);
            showDialog(
                barrierDismissible: false,
                context: context,
                builder: (BuildContext context) {
                  return ShowAlert("Indent updated and approved!", false);
                });
            await Future.delayed(const Duration(milliseconds: 900));
            rootNavigator.pop();
            // The list that opened this screen still holds the Site Engineer's
            // original values. Hand back what was saved so it can drop the
            // approved indent and reload from the server.
            final savedIndent = <String, dynamic>{
              if (this.indent is Map) ...Map<String, dynamic>.from(this.indent),
              'id': this.indent['id'],
              'status': 'approved',
              'project_id': projectId,
              'project_name': projectName,
              'material': material,
              'quantity': quantityTextController.text,
              'unit': unit,
              'purpose': purposeTextController.text,
            };
            final finish = widget.onFinished;
            if (finish != null) {
              finish(savedIndent);
            } else if (mounted) {
              Navigator.pop(context, savedIndent);
            }

            //set_response_text(response.body);
          },
        )
      ],
    );
  }
}
