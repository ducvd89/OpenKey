# OpenKey cho Linux

Bộ gõ tiếng Việt OpenKey dưới dạng addon cho [fcitx5](https://fcitx-im.org). Dùng chung bộ máy gõ (`Sources/OpenKey/engine`) với bản macOS và Windows, nên có cùng kiểu gõ, kiểm tra chính tả, tự khôi phục từ tiếng Anh và gõ tắt.

Bản Linux còn mới (0.2.0) và chưa được thử rộng rãi. Bộ máy gõ được kiểm thử tự động, nhưng phần tích hợp với fcitx5 thì mới chạy thử trong CI.

## Khác bản macOS

- Chữ đang gõ hiện ở dạng preedit (có gạch chân) cho tới khi hết từ, rồi mới được gửi vào ứng dụng. Cách này chạy được trên cả X11 và Wayland, nhưng không giống kỹ thuật `Backspace` của bản macOS.
- Chuyển Anh ↔ Việt dùng phím chuyển bộ gõ của fcitx5 (mặc định `Ctrl+Space`), không có phím tắt riêng.
- Luôn xuất Unicode dựng sẵn. Chưa có chuyển mã và quy tắc theo ứng dụng.

## Wayland: gõ trực tiếp, không gạch chân

Mặc định chữ đang gõ hiện ở dạng preedit (có gạch chân). Trong `fcitx5-configtool` → OpenKey → Cấu hình, đặt **Cách gửi chữ = 1** để OpenKey sửa thẳng vào văn bản của ứng dụng: mỗi phím gửi một lệnh "xoá N ký tự, gõ chữ này" (`delete_surrounding_text` kèm `commit_string`, giao thức Wayland xử lý cùng lúc), nên chữ không gạch chân và gần giống cách bản macOS gõ bằng `Backspace`.

- Chỉ dùng được với ứng dụng báo hỗ trợ "surrounding text" (GTK, Qt, Chromium/Electron chạy Wayland gốc với `--enable-wayland-ime`...). Ứng dụng nào không báo, OpenKey tự quay về preedit cho riêng ứng dụng đó.
- Ứng dụng nào báo hỗ trợ nhưng gõ sai (chữ bị nhân đôi hoặc mất chữ), thêm tên chương trình vào ô **Ứng dụng luôn dùng preedit**, ví dụ `firefox,code`. Trên Wayland, fcitx5 không phải lúc nào cũng biết tên ứng dụng, nên nếu không thấy tác dụng, hãy cho tôi biết ứng dụng nào để thêm cách nhận diện khác.
- Ứng dụng XWayland đi qua XIM/GTK nên thường không hỗ trợ cách này.
- Với KDE Plasma, nhớ chọn fcitx5 trong *Cài đặt hệ thống → Bàn phím → Bàn phím ảo*.

## Cài trên Arch Linux

Tải `fcitx5-openkey-*.pkg.tar.zst` từ trang [Releases](https://github.com/ducvd89/OpenKey/releases) (bản có tên `linux-…`), rồi:

```
sudo pacman -U fcitx5-openkey-*.pkg.tar.zst
```

Hoặc tự build từ PKGBUILD trong thư mục này:

```
cd Sources/OpenKey/linux
makepkg -si
```

Sau đó:

1. Cài fcitx5 nếu chưa có (`sudo pacman -S fcitx5 fcitx5-configtool fcitx5-gtk fcitx5-qt`) và đặt biến môi trường cho phiên làm việc:
   ```
   GTK_IM_MODULE=fcitx
   QT_IM_MODULE=fcitx
   XMODIFIERS=@im=fcitx
   ```
2. Chạy `fcitx5-configtool`, thêm **OpenKey** vào danh sách bộ gõ (bỏ chọn "Chỉ hiện bộ gõ theo ngôn ngữ hiện tại" nếu không thấy).
3. Đăng xuất, đăng nhập lại, rồi bấm `Ctrl+Space` để bật bộ gõ.

Chỉnh kiểu gõ và các tuỳ chọn trong `fcitx5-configtool` → Bộ gõ → OpenKey → Cấu hình.

## Gõ tắt

Tạo `~/.config/openkey/macros.txt`, mỗi dòng một mục theo dạng `viết tắt:nội dung`:

```
btw:by the way
vn:Việt Nam
```

Lưu lại bảng cấu hình của OpenKey trong `fcitx5-configtool` (hoặc khởi động lại fcitx5 bằng `fcitx5 -r`) để nạp lại.

## Build

```
cmake -S Sources/OpenKey/linux/fcitx5 -B build -DCMAKE_BUILD_TYPE=Release
cmake --build build
ctest --test-dir build --output-on-failure
```

Cần `cmake`, trình biên dịch C++17 và gói phát triển của fcitx5 (trên Arch là gói `fcitx5`). Đặt `-DBUILD_ADDON=OFF` để chỉ build bài kiểm tra, không cần fcitx5.
