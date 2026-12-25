// Print std::hash<std::string> of stdin (one trailing newline stripped).
// OpenRGB stores this hash in LogManager.dialog_no_show_hashes when "Don't show this message
// again" is ticked; the image pre-seeds it for warnings that are expected in a container.
#include <functional>
#include <iostream>
#include <iterator>
#include <string>

int main()
{
    std::string text((std::istreambuf_iterator<char>(std::cin)), std::istreambuf_iterator<char>());
    if(!text.empty() && text.back() == '\n')
    {
        text.pop_back();
    }
    std::cout << std::hash<std::string>{}(text) << '\n';
    return 0;
}
