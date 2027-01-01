import Foundation

/// 央广（中央广播电视总台）19 个国家级频率。
///
/// 蜻蜓 FM 上没有这些台，所以单独内置。
/// 它们的直播地址不是固定串：官方接口每次返回的 key 都会变，
/// 必须播放前实时请求，这部分在 RadioStreamResolver 里做。
enum CentralRadio {

    /// (台名, contentId, 台标)
    private static let raw: [(String, String, String)] = [
        ("中国之声", "639", "https://ytmedia.radio.cn/CCYT%2F202302%2F09%2F16%2FooaRWbtET4tHDAMFR2023020916528.png"),
        ("经济之声", "640", "https://ytmedia.radio.cn/CCYT%2F202302%2F09%2F16%2FUgh1gKpGMpZRjhaxOz3lk4xS2023020916974.png"),
        ("音乐之声", "641", "https://ytmedia.radio.cn/CCYT%2F202302%2F09%2F17%2Fj5t4Bt3drpLhkZnDREc2023020917793.png"),
        ("经典音乐广播", "642", "https://ytmedia.radio.cn/CCYT%2F202302%2F09%2F17%2FHRdlznt8YcKTRJdZsE8SXJRsFzZaVJlJJ2023020917172.png"),
        ("台海之声", "643", "https://ytmedia.radio.cn/CCYT%2F202306%2F12%2F18%2FTmqb0FNuYzW6u5Ym7LhxxSemBelX3h7I70gh2023061218805.jpg"),
        ("神州之声", "644", "https://ytmedia.radio.cn/CCYT%2F202306%2F12%2F18%2F22NcNJxAjbe3NgbLCNZfH6fWW2q6VhCo2W2023061218376.jpg"),
        ("大湾区之声", "645", "https://ytmedia.radio.cn/CCYT%2F202306%2F12%2F18%2Fzmco8RqfK6wcZu7BZCv2023061218737.jpg"),
        ("香港之声", "646", "https://ytmedia.radio.cn/CCYT%2F202306%2F12%2F18%2F1E202306121836.jpg"),
        ("民族之声", "647", "https://ytmedia.radio.cn/25010/adfile/202310/13/16/pUugab0CYIwg1hEFuid2023101316616.jpg"),
        ("文艺之声", "648", "https://ytmedia.radio.cn/CCYT%2F202302%2F09%2F17%2FyxIcj6Jaem8nTuSZiQGzESHnX2023020917766.png"),
        ("老年之声", "649", "https://ytmedia.radio.cn/CCYT%2F202302%2F10%2F14%2F9iLXHwkkaOWXQtMFpl2023021014630.png"),
        ("藏语广播", "650", "https://ytmedia.radio.cn/25010/adfile/202310/13/16/QVkMVRVlYkS5QIqxueAPtPg4hx99yGnmX9QG7Jnzdw2023101316660.jpg"),
        ("维吾尔语广播", "651", "https://ytmedia.radio.cn/25010/adfile/202310/13/16/Gtr71eiTMz8Lzs5tcaZD4wq2frDAeLqMX3Es90BIk0uCti2023101316420.jpg"),
        ("中国交通广播", "653", "https://ytmedia.radio.cn/CCYT%2F202505%2F19%2F18%2F8jLzVYGQuoQrHLIljfYQxUeOssaU12f5xAiFGZr2025051918831.jpg"),
        ("中国乡村之声", "654", "https://ytmedia.radio.cn/25010/adfile/202311/09/17/5FXrZWPJp8CDoNPuD4FeEIZL73X1XbqggPosRo4PYBwasg4w12023110917670.jpg"),
        ("哈萨克语广播", "655", "https://ytmedia.radio.cn/25010/adfile/202310/13/17/Vdr0aD733JLDXao4HZ5HYR6osONcAvIV1hZRiZOzTon2023101317621.jpg"),
        ("南海之声", "664", "https://ytmedia.radio.cn/25010/adfile/202604/10/14/F02h0R2026041014423.jpg"),
        ("环球资讯广播", "692", "https://ytmedia.radio.cn/CCYT%2F202302%2F09%2F16%2F78TPTKDEspxwVe2m9DzSNW2xBHcNHIIUkkF2023020916167.png"),
        ("英语资讯广播 CGTN Radio", "734", "https://ytmedia.radio.cn/CCYT%2F202302%2F10%2F14%2FpDZEJjU92023021014157.png")
    ]

    static let stations: [RadioStation] = raw.map { item in
        RadioStation(
            resId: "cnr-" + item.1,
            name: item.0,
            province: "中央台",
            city: "",
            frequency: "",
            cover: item.2
        )
    }

    /// resId 里带的 contentId，例如 cnr-639 → 639
    static func contentId(from resId: String) -> String? {
        guard resId.hasPrefix("cnr-") else { return nil }
        return String(resId.dropFirst(4))
    }
}
