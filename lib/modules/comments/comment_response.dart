import 'package:kazumi/modules/comments/comment_item.dart';

class CommentResponse {
  List<CommentItem> commentList;
  int total;

  CommentResponse({
    required this.commentList,
    required this.total,
  });

  factory CommentResponse.fromJson(Map<String, dynamic> json) {
    final dynamic rawList = json['list'] ?? json['data'];
    final dynamic rawTotal = json['total'];
    if (rawList is! List || rawTotal is! int) {
      throw const FormatException('Bangumi 评论数据格式异常');
    }
    final resCommentList = rawList.map((i) {
      if (i is! Map) {
        throw const FormatException('Bangumi 评论数据格式异常');
      }
      return CommentItem.fromJson(Map<String, dynamic>.from(i));
    }).toList();
    return CommentResponse(
      commentList: resCommentList,
      total: rawTotal,
    );
  }

  factory CommentResponse.fromTemplate() {
    return CommentResponse(
      commentList: [],
      total: 0,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'list': commentList,
      'total': total,
    };
  }
}

class EpisodeCommentResponse {
  List<EpisodeCommentItem> commentList;

  EpisodeCommentResponse({
    required this.commentList,
  });

  factory EpisodeCommentResponse.fromJson(List<dynamic> json) {
    final resCommentList = json.map((i) {
      if (i is! Map) {
        throw const FormatException('Bangumi 评论数据格式异常');
      }
      return EpisodeCommentItem.fromJson(Map<String, dynamic>.from(i));
    }).toList();
    return EpisodeCommentResponse(
      commentList: resCommentList,
    );
  }

  factory EpisodeCommentResponse.fromTemplate() {
    return EpisodeCommentResponse(
      commentList: [],
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'list': commentList,
    };
  }
}

class CharacterCommentResponse {
  List<CharacterCommentItem> commentList;

  CharacterCommentResponse({
    required this.commentList,
  });

  factory CharacterCommentResponse.fromJson(List<dynamic> json) {
    final resCommentList = json.map((i) {
      if (i is! Map) {
        throw const FormatException('Bangumi 评论数据格式异常');
      }
      return CharacterCommentItem.fromJson(Map<String, dynamic>.from(i));
    }).toList();
    return CharacterCommentResponse(
      commentList: resCommentList,
    );
  }

  factory CharacterCommentResponse.fromTemplate() {
    return CharacterCommentResponse(
      commentList: [],
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'list': commentList,
    };
  }
}
